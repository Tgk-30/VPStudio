import CryptoKit
import Foundation

struct StreamRecoveryContext: Codable, Sendable, Equatable, Hashable {
    var infoHash: String
    var preferredService: DebridServiceType?
    var magnetURI: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var mediaID: String?
    var mediaType: MediaType?
    var torrentId: String?
    var resolvedDebridService: String?
    var resolvedFileName: String?
    var resolvedFileSizeBytes: Int64?
    /// Nil is the legacy/local-debrid authority. Kept optional so recovery
    /// contexts saved by earlier builds decode without a migration.
    var resolutionAuthority: StreamResolutionAuthority?
    /// Playback may renew this link, but does not own the provider transfer.
    /// Optional so existing watch/download contexts decode unchanged.
    var reuseExistingTransferOnly: Bool?
    /// One-way proof for reacquiring a direct source through its indexer.
    /// This never contains a URL, headers, or a debrid transfer identifier.
    var directResumeDigest: String?
    /// The chosen release said "3D" without a layout (`StreamInfo.releaseClaims3D`).
    var releaseClaims3D: Bool?

    var effectiveResolutionAuthority: StreamResolutionAuthority {
        resolutionAuthority ?? .localDebrid
    }

    /// The provider that actually delivered the file, not the preference
    /// passed to the resolver or the label displayed in the picker.
    var resolvedDebridServiceType: DebridServiceType? {
        guard let raw = resolvedDebridService?.lowercased() else { return nil }
        if effectiveResolutionAuthority == .yawfStream {
            switch raw {
            case "rd": return .realDebrid
            case "tb": return .torBox
            case "ad": return .allDebrid
            case "pm": return .premiumize
            default: break
            }
        }
        return DebridServiceType(rawValue: raw)
    }

    init?(
        infoHash: String,
        preferredService: DebridServiceType? = nil,
        magnetURI: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        mediaID: String? = nil,
        mediaType: MediaType? = nil,
        torrentId: String? = nil,
        resolvedDebridService: String? = nil,
        resolvedFileName: String? = nil,
        resolvedFileSizeBytes: Int64? = nil,
        resolutionAuthority: StreamResolutionAuthority? = nil,
        reuseExistingTransferOnly: Bool? = nil,
        directResumeDigest: String? = nil
    ) {
        let normalizedHash = infoHash
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalizedHash.isEmpty else { return nil }

        self.infoHash = normalizedHash
        self.preferredService = preferredService
        self.magnetURI = Self.normalizedOptionalString(magnetURI)
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.mediaID = Self.normalizedOptionalString(mediaID)
        self.mediaType = mediaType
        self.torrentId = Self.normalizedOptionalString(torrentId)
        self.resolvedDebridService = Self.normalizedOptionalString(resolvedDebridService)
        self.resolvedFileName = Self.normalizedOptionalString(resolvedFileName)
        self.resolvedFileSizeBytes = Self.normalizedByteCount(resolvedFileSizeBytes)
        self.resolutionAuthority = resolutionAuthority
        self.reuseExistingTransferOnly = reuseExistingTransferOnly
        self.directResumeDigest = directResumeDigest
    }

    private static func normalizedOptionalString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func normalizedByteCount(_ value: Int64?) -> Int64? {
        guard let value, value > 0 else { return nil }
        return value
    }
}

struct StreamInfo: Codable, Sendable, Identifiable, Equatable, Hashable {
    private static let playbackVariantKey = SymmetricKey(size: .bits256)
    private static let maxRequestHeaderValueLength = 2_048
    private static let allowedRequestHeaderNames: [String: String] = [
        "accept": "Accept",
        "accept-language": "Accept-Language",
        "origin": "Origin",
        "referer": "Referer",
        "referrer": "Referer",
        "user-agent": "User-Agent",
    ]

    private enum CodingKeys: String, CodingKey {
        case streamURL
        case quality
        case codec
        case audio
        case source
        case hdr
        case fileName
        case sizeBytes
        case debridService
        case recoveryContext
    }

    var id: String {
        let base = redactedPlaybackID
        if let playbackVariant, playbackVariant.base == base { return playbackVariant.id }
        return base
    }

    var redactedPlaybackID: String {
        "\(debridService)-\(fileName)-\(quality.rawValue)-\(codec.rawValue)-\(transportIdentity)"
    }

    // Only live collisions need this key. Never persist it or expose raw query
    // values/headers in a row identifier, checkpoint owner or playback log.
    private var playbackVariant: (base: String, id: String)?

    /// A retained capability, not a URL transport or a restorable credential.
    /// Intentionally excluded from CodingKeys, equality and hashing.
    private(set) var sourceInput: (any NativeSourceInput)?

    func withSourceInput(_ input: any NativeSourceInput) -> Self {
        var copy = self
        copy.sourceInput = input
        return copy
    }

    /// A restored or invalidated capability must never fall through to HTTP.
    static func isSourcePlaceholder(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), host.hasSuffix(".invalid") else { return false }
        return UUID(uuidString: String(host.dropLast(8))) != nil
    }

    var streamURL: URL {
        didSet {
            if streamURL != oldValue {
                sourceInput = nil
                playbackVariant = nil
                issuedReadyFile = nil
                issuedDebridFile = nil
                managedDownloadID = nil
                savedResumeRepresentation = nil
                #if os(visionOS)
                verifiedNative3D = nil
                #endif
            }
        }
    }
    var quality: VideoQuality
    var codec: VideoCodec
    var audio: AudioFormat
    var source: SourceType
    var hdr: HDRFormat
    var fileName: String {
        didSet { if fileName != oldValue { sourceInput = nil } }
    }
    var sizeBytes: Int64? {
        didSet { if sizeBytes != oldValue { sourceInput = nil } }
    }
    var debridService: String
    var recoveryContext: StreamRecoveryContext?
    var requestHeaders: [String: String]? = nil {
        didSet {
            if requestHeaders != oldValue {
                sourceInput = nil
                playbackVariant = nil
                issuedReadyFile = nil
                issuedDebridFile = nil
            }
        }
    }
    /// Runtime-only provenance: `true` when this stream URL was minted directly by
    /// a trusted debrid service's direct-download endpoint (e.g. TorBox
    /// `requestdl`) and has already passed `DebridRemoteStreamURLPolicy` SSRF
    /// validation. Like `requestHeaders`, it is excluded from `CodingKeys` and from
    /// Equatable/Hashable, so it never survives a Codable round-trip — a
    /// reconstructed stream must re-earn it. It lets the playback preflight bypass
    /// trust the mint site instead of a CDN host allowlist, so a new TorBox CDN
    /// host cannot silently reintroduce the extra-connection token-starvation bug.
    var isTrustedDebridDirectURL: Bool = false
    /// Runtime-only provenance for a stream capability minted by a server the
    /// user explicitly configured (currently YAWF Stream). This permits a
    /// self-hosted LAN origin while keeping redirects pinned to that same
    /// origin. It is intentionally excluded from Codable/equality/hash just like
    /// request headers and trusted direct-debrid provenance.
    var isTrustedConfiguredServerURL: Bool = false
    /// The same-origin capability for an exact file from YAWF's ready-only
    /// resolver. A replacement URL, headers or Codable round-trip loses it.
    private var issuedReadyFile: (name: String, size: Int64)?

    var issuedReadyFileLength: Int64? {
        guard isTrustedConfiguredServerURL, let issuedReadyFile,
              issuedReadyFile.name == fileName, issuedReadyFile.size == sizeBytes else { return nil }
        return issuedReadyFile.size
    }
    /// Runtime-only permission to inspect an AVI whose current ready-only YAWF
    /// resolution omitted the codec. This is not a codec or compatibility claim.
    var permitsUntaggedReadyAVIInspection: Bool = false
    /// Issued only after a debrid provider rechecks an exact finished file.
    /// Unlike a configured-server capability, this does not permit private origins.
    private var issuedDebridFile: (reference: DebridReadyTransferReference, requiresURLResolution: Bool)?

    var issuedDebridFileLength: Int64? {
        guard !isTrustedConfiguredServerURL, let file = issuedDebridFile?.reference,
              let length = file.sizeBytes, file.matches(fileName: fileName, size: sizeBytes),
              file.service.rawValue == debridService else { return nil }
        if let recoveryContext {
            guard recoveryContext.effectiveResolutionAuthority == .localDebrid,
                  recoveryContext.torrentId == file.torrentID, file.matchesHash(recoveryContext.infoHash),
                  recoveryContext.resolvedDebridService == file.service.rawValue,
                  file.matches(fileName: recoveryContext.resolvedFileName, size: recoveryContext.resolvedFileSizeBytes)
            else { return nil }
        }
        return length
    }

    var issuedDebridFileRequiresURLResolution: Bool {
        issuedDebridFileLength != nil && issuedDebridFile?.requiresURLResolution == true
    }
    /// Live identity of a managed download. Not a transport field or restored
    /// through Codable. Only its opaque token is written to local History.
    var downloadedCopyFingerprint: String?
    var managedDownloadID: String?
    // A download row and its size identify the selection, not the file
    // opened during this attempt. Keep that proof only in the live stream.
    private(set) var savedResumeRepresentation: NativeMediaFileReader.RepresentationPin?

    var localCheckpointFingerprint: String? {
        streamURL.isFileURL && debridService == "local" ? downloadedCopyFingerprint : nil
    }

    func pinningSavedResumeFile() -> Self? {
        guard managedDownloadID != nil, localCheckpointFingerprint != nil else { return nil }
        if savedResumeRepresentation != nil { return savedResumeFileIsUnchanged ? self : nil }
        guard let reader = try? NativeMediaFileReader(url: streamURL) else { return nil }
        var pinned = self
        pinned.savedResumeRepresentation = reader.representationPin
        return pinned
    }

    var savedResumeFileIsUnchanged: Bool {
        savedResumeRepresentation?.stillDescribes(streamURL) ?? true
    }

    /// The release chosen for this stream says "3D" without naming a layout
    /// (`ThreeDReleaseName`). A file name or container that gives a layout
    /// still decides. Kept on the recovery context too, so Continue Watching,
    /// History, a restored session and a renewed link keep it; a stream with
    /// no recovery context keeps it for this run only (not in `CodingKeys`,
    /// equality or hashing).
    var releaseClaims3D: Bool { claimedRelease3D || recoveryContext?.releaseClaims3D == true }
    private var claimedRelease3D = false
    /// The chosen release's title was read for a claim (either way) this run.
    /// The file-name fallback below never second-guesses that answer.
    private var releaseTitleChecked = false

    func claiming3D(from releaseTitle: String, catalogueTitle: String?) -> Self {
        var copy = self
        copy.releaseTitleChecked = true
        guard ThreeDReleaseName.claims3DWithoutLayout(releaseTitle, catalogueTitle: catalogueTitle) else { return copy }
        return copy.carrying3DClaim(true)
    }

    /// The fallback where no chosen release title is known (a download, a
    /// stream restored after a relaunch, a History row saved before the claim
    /// existed): the file's own name makes the same claim, with the media
    /// title's own words set aside ("Step.Up.3D.2010.1080p" for "Step Up 3D"
    /// makes none). No media title, a name that gives a layout, or a name
    /// without "3D" changes nothing.
    func claiming3DFromFileName(mediaTitle: String?) -> Self {
        guard !releaseClaims3D, !releaseTitleChecked,
              let mediaTitle, !mediaTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              SpatialVideoTitleDetector.stereoMode(fromTitle: fileName, codecHint: codec.rawValue) == .mono,
              ThreeDReleaseName.claims3DWithoutLayout(fileName, catalogueTitle: mediaTitle) else { return self }
        return carrying3DClaim(true)
    }

    /// A saved context's 3D claim, for the stream resolved from it again.
    func keeping3DClaim(of context: StreamRecoveryContext) -> Self {
        context.releaseClaims3D == true && !releaseClaims3D ? carrying3DClaim(true) : self
    }

    /// The same file's 3D claim, for a stream that replaces `other`.
    func inheriting3DClaim(from other: StreamInfo) -> Self {
        var copy = other.releaseClaims3D && !releaseClaims3D ? carrying3DClaim(true) : self
        copy.releaseTitleChecked = copy.releaseTitleChecked || other.releaseTitleChecked
        return copy
    }

    private func carrying3DClaim(_ claim: Bool) -> Self {
        var copy = self
        copy.claimedRelease3D = claim
        if claim { copy.recoveryContext?.releaseClaims3D = true }
        return copy
    }

    #if os(visionOS)
    private var verifiedNative3D: DownloadNative3DProof?

    func withVerifiedNative3D(_ proof: DownloadNative3DProof) -> Self? {
        guard proof.stillDescribes(self), savedResumeFileIsUnchanged else { return nil }
        var checked = self
        checked.verifiedNative3D = proof
        return checked
    }
    #endif

    var requiresVerifiedNative3D: Bool {
        #if os(visionOS)
        verifiedNative3D != nil
        #else
        false
        #endif
    }

    var verifiedNative3DFileIsUnchanged: Bool {
        #if os(visionOS)
        verifiedNative3D?.stillDescribes(self) ?? true
        #else
        true
        #endif
    }

    var remoteTransferID: String? {
        recoveryContext?.torrentId
    }

    init(
        streamURL: URL,
        quality: VideoQuality,
        codec: VideoCodec,
        audio: AudioFormat,
        source: SourceType,
        hdr: HDRFormat,
        fileName: String,
        sizeBytes: Int64?,
        debridService: String,
        recoveryContext: StreamRecoveryContext? = nil,
        requestHeaders: [String: String]? = nil
    ) {
        self.streamURL = streamURL
        self.quality = quality
        self.codec = codec
        self.audio = audio
        self.source = source
        self.hdr = hdr
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.debridService = debridService
        self.recoveryContext = recoveryContext
        self.requestHeaders = Self.normalizedRequestHeaders(requestHeaders)
    }

    func withRecoveryContext(_ recoveryContext: StreamRecoveryContext?) -> StreamInfo {
        var copy = self
        copy.recoveryContext = recoveryContext
        return copy
    }

    func withStreamURL(_ streamURL: URL) -> StreamInfo {
        var copy = self
        if copy.streamURL != streamURL {
            copy.downloadedCopyFingerprint = nil
            copy.permitsUntaggedReadyAVIInspection = false
        }
        copy.streamURL = streamURL
        return copy
    }

    func withRequestHeaders(_ requestHeaders: [String: String]?) -> StreamInfo {
        var copy = self
        copy.requestHeaders = Self.normalizedRequestHeaders(requestHeaders)
        return copy
    }

    func matchesPlaybackRequest(_ other: StreamInfo) -> Bool {
        streamURL == other.streamURL && requestHeaders == other.requestHeaders && sourceInput === other.sourceInput
    }

    func identifyingPlaybackVariant(matching existing: StreamInfo? = nil) -> StreamInfo {
        let base = redactedPlaybackID
        var copy = self
        if let existing, existing.redactedPlaybackID == base, matchesPlaybackRequest(existing) {
            copy.playbackVariant = existing.playbackVariant
            return copy
        }
        guard !streamURL.isFileURL else { return copy }
        let headers = requestHeaders ?? [:]
        let fields = [base, streamURL.absoluteString] + headers.keys.sorted().flatMap { [$0, headers[$0] ?? ""] }
        var bytes = Data()
        for field in fields {
            var length = UInt64(field.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: field.utf8)
        }
        let digest = HMAC<SHA256>.authenticationCode(for: bytes, using: Self.playbackVariantKey)
        copy.playbackVariant = (base, "variant-" + Data(digest).base64EncodedString())
        return copy
    }

    /// Marks this stream as a trusted, already-validated direct playback URL minted
    /// by a debrid service. See `isTrustedDebridDirectURL`.
    func markingTrustedDebridDirectURL() -> StreamInfo {
        var copy = self
        copy.isTrustedDebridDirectURL = true
        return copy
    }

    func markingTrustedConfiguredServerURL(issuedReadyFile: Bool = false) -> StreamInfo {
        var copy = self
        copy.isTrustedConfiguredServerURL = true
        if issuedReadyFile, let sizeBytes, sizeBytes > 0, requestHeaders == nil {
            copy.issuedReadyFile = (fileName, sizeBytes)
        }
        return copy
    }

    func confirmingDebridFile(_ reference: DebridReadyTransferReference, requiresURLResolution: Bool = false) -> StreamInfo {
        guard !streamURL.isFileURL, !isTrustedConfiguredServerURL,
              debridService == reference.service.rawValue, reference.sizeBytes != nil,
              reference.matches(fileName: fileName, size: sizeBytes) else { return self }
        var copy = self
        copy.issuedDebridFile = (reference, requiresURLResolution)
        return copy
    }

    static func normalizedRequestHeaders(_ headers: [String: String]?) -> [String: String]? {
        guard let headers else { return nil }

        let normalized = headers.reduce(into: [String: String]()) { result, pair in
            let rawName = pair.key
            let rawValue = pair.value
            guard rawName.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n:")) == nil else { return }
            guard rawValue.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n")) == nil else { return }

            let name = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            guard let canonicalName = allowedRequestHeaderNames[name.lowercased()] else { return }
            guard let value = normalizedRequestHeaderValue(value, canonicalName: canonicalName) else { return }
            result[canonicalName] = value
        }

        return normalized.isEmpty ? nil : normalized
    }

    private static func normalizedRequestHeaderValue(_ value: String, canonicalName: String) -> String? {
        guard !value.isEmpty,
              value.utf8.count <= maxRequestHeaderValueLength,
              value.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }

        if canonicalName == "Origin" || canonicalName == "Referer" {
            guard isPublicHTTPHeaderURL(value),
                  !containsCredentialMaterial(inHeaderURLString: value) else { return nil }
        }

        return value
    }

    private static func isPublicHTTPHeaderURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              !PrivateNetworkHostPolicy.isPrivateOrReserved(host: host) else {
            return false
        }
        return true
    }

    private static func containsCredentialMaterial(inHeaderURLString value: String) -> Bool {
        guard let url = URL(string: value) else {
            return true
        }

        return url.user != nil
            || url.password != nil
            || SensitiveURLQueryPolicy.containsSensitiveQueryItem(in: url)
            || SensitiveURLQueryPolicy.containsSensitiveFragment(in: url)
    }

    private var transportIdentity: String {
        guard var components = URLComponents(url: streamURL, resolvingAgainstBaseURL: false) else {
            return streamURL.absoluteString
        }

        components.query = nil
        components.fragment = nil

        if let normalizedURL = components.url {
            return normalizedURL.absoluteString
        }

        let normalizedString = components.string ?? ""
        return normalizedString.isEmpty ? streamURL.absoluteString : normalizedString
    }

    // `requestHeaders` is a runtime-only field: it is intentionally excluded from
    // `CodingKeys`, so it never survives a Codable round-trip (always decodes to
    // `nil`). The synthesized Equatable/Hashable would still include it, which made
    // equality depend on a field that the encoded form drops — a `StreamInfo`
    // carrying headers would compare unequal to its own round-tripped copy. That
    // inconsistency propagated up through `PlayerSessionRequest` and broke
    // `dismissWindow(id:value:)` window matching. Custom conformance keeps equality
    // and hashing consistent with the Codable contract by excluding `requestHeaders`.
    static func == (lhs: StreamInfo, rhs: StreamInfo) -> Bool {
        lhs.streamURL == rhs.streamURL
            && lhs.quality == rhs.quality
            && lhs.codec == rhs.codec
            && lhs.audio == rhs.audio
            && lhs.source == rhs.source
            && lhs.hdr == rhs.hdr
            && lhs.fileName == rhs.fileName
            && lhs.sizeBytes == rhs.sizeBytes
            && lhs.debridService == rhs.debridService
            && lhs.recoveryContext == rhs.recoveryContext
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(streamURL)
        hasher.combine(quality)
        hasher.combine(codec)
        hasher.combine(audio)
        hasher.combine(source)
        hasher.combine(hdr)
        hasher.combine(fileName)
        hasher.combine(sizeBytes)
        hasher.combine(debridService)
        hasher.combine(recoveryContext)
    }

    var sizeString: String {
        guard let bytes = sizeBytes else { return "" }
        let gb = Double(bytes) / 1_073_741_824
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576
        return String(format: "%.0f MB", mb)
    }

    /// A buffer-sizing hint, not a change to the advertised quality, source
    /// limits or playback identity. Delivery URLs often have no filename.
    nonisolated var hasUltraHDHint: Bool {
        quality == .uhd4k || VideoQuality.parse(from: fileName) == .uhd4k
    }

    var qualityBadge: String {
        var parts: [String] = []
        if quality != .unknown { parts.append(quality.rawValue) }
        if hdr != .sdr { parts.append(hdr.rawValue) }
        if codec != .unknown { parts.append(codec.rawValue) }
        if audio != .unknown { parts.append(audio.rawValue) }
        return parts.joined(separator: " / ")
    }
}

extension StreamInfo {
    /// Direct-play contract (see `DirectPlayPolicy`): VPStudio always plays the
    /// stream's bytes directly through a native engine — never transcodes or
    /// remuxes. Computed, no stored property / schema change.
    var playbackMode: PlaybackMode {
        DirectPlayPolicy.playbackMode(for: self)
    }

    /// Convenience flag, backed by `DirectPlayPolicy`. Always true today.
    var isDirectPlay: Bool {
        DirectPlayPolicy.isDirectPlay(self)
    }
}

extension StreamRecoveryContext {
    func matchesDirectResume(_ other: StreamRecoveryContext?) -> Bool {
        guard let digest = directResumeDigest, let other,
              digest.hasPrefix("v1:"), digest.utf8.count == 67,
              digest == other.directResumeDigest else { return false }
        return mediaType == other.mediaType && seasonNumber == other.seasonNumber
            && episodeNumber == other.episodeNumber
    }

    func matchesSavedPlayback(_ history: WatchHistory, type: MediaType, mediaIDs: Set<String>,
                              cachedEpisode: Episode? = nil) -> Bool {
        if let mediaType, mediaType != type { return false }
        if let mediaID, !mediaIDs.contains(mediaID) { return false }
        guard let episodeID = history.episodeId else {
            return type == .movie && seasonNumber == nil && episodeNumber == nil
        }
        guard type == .series else { return false }
        if let coordinates = TraktEpisodeIdentifierPolicy.seasonEpisode(from: episodeID) {
            return seasonNumber == coordinates.season && episodeNumber == coordinates.episode
        }
        // Only a series-checked cached catalog row may supply opaque ID coordinates.
        guard let cachedEpisode else { return false }
        return seasonNumber == cachedEpisode.seasonNumber && episodeNumber == cachedEpisode.episodeNumber
    }

    func borrowingReadyTransfer(mediaID: String?, mediaType: MediaType?) -> Self? {
        guard DebridReadyTransferReference(context: self) != nil else { return nil }
        var result = self
        result.mediaID = mediaID ?? self.mediaID
        result.mediaType = mediaType ?? self.mediaType
        result.reuseExistingTransferOnly = true
        return result
    }

    func enrichedForDownloadPersistence(
        fileName: String,
        sizeBytes: Int64?,
        debridService: String
    ) -> StreamRecoveryContext {
        StreamRecoveryContext(
            infoHash: infoHash,
            preferredService: preferredService,
            magnetURI: magnetURI,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            mediaID: mediaID,
            mediaType: mediaType,
            torrentId: torrentId,
            resolvedDebridService: debridService,
            resolvedFileName: fileName,
            resolvedFileSizeBytes: sizeBytes,
            resolutionAuthority: resolutionAuthority,
            reuseExistingTransferOnly: reuseExistingTransferOnly
        ) ?? self
    }
}

extension WatchHistory {
    private var decodedPlaybackContext: StreamRecoveryContext? {
        guard let recoveryContextJSON else { return nil }
        return try? JSONDecoder().decode(StreamRecoveryContext.self, from: Data(recoveryContextJSON.utf8))
    }

    var savedReadyTransfer: DebridReadyTransferReference? {
        decodedPlaybackContext.flatMap(DebridReadyTransferReference.init(context:))
    }

    var savedDirectPlaybackContext: StreamRecoveryContext? {
        guard let context = decodedPlaybackContext, context.directResumeDigest != nil else { return nil }
        return context
    }

    func savedPlaybackContext(type: MediaType, mediaIDs: Set<String>, cachedEpisode: Episode?) -> StreamRecoveryContext? {
        guard let context = decodedPlaybackContext,
              context.matchesSavedPlayback(self, type: type, mediaIDs: mediaIDs, cachedEpisode: cachedEpisode)
        else { return nil }
        return context
    }
}
