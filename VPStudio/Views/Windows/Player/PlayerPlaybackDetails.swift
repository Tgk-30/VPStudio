import Foundation

/// A rendition change need not change the aspect ratio. Don't resize the
/// window to update About, or carry the previous decoder's size to a new item.
struct PlayerPlaybackPicture: Equatable {
    private let owner: ObjectIdentifier
    private let size: CGSize

    init?(owner: AnyObject, size: CGSize?) {
        guard let size, Self.valid(size) else { return nil }
        self.owner = ObjectIdentifier(owner)
        self.size = size
    }

    func size(for current: AnyObject?) -> CGSize? {
        guard let current, ObjectIdentifier(current) == owner else { return nil }
        return size
    }

    static func valid(_ size: CGSize) -> Bool {
        (1...65_536).contains(size.width) && (1...65_536).contains(size.height)
    }
}

/// The dock and About must agree on the active decoder. Neither the saved
/// preference nor the release name tells us which picture is on screen.
struct PlayerPictureSignal: Equatable {
    let player: PlayerEngineKind
    let engine: String
    let explanation: String?
    private let measuredSize: CGSize?
    var picture: String? { PlayerPlaybackDetails.dimensions(measuredSize, unit: "px") }
    var compactPicture: String? { PlayerPlaybackDetails.dimensions(measuredSize, unit: nil) }

    init(activeEngine: PlayerEngineKind, streamID: String, route: PlayerPlaybackEngineRoute?,
         nativeBridge: Bool, picture: CGSize?) {
        player = activeEngine
        switch activeEngine {
        case .avPlayer:
            engine = activeEngine.displayName
            explanation = nativeBridge ? "VPStudio prepares this file for Apple's player." : nil
        case .ksPlayer where route?.isCompatibilityRecovery(for: streamID) == true:
            engine = "VPStudio Player fallback"
            explanation = "Apple's player couldn’t open this version. Try another version for Apple expanded view."
        case .ksPlayer where route?.playbackMode == .ksPlayerDirect
                && route?.engineOrder(for: streamID).contains(.ksPlayer) == true:
            engine = PlayerPlaybackMode.ksPlayerDirect.title
            explanation = "For Apple expanded view, choose Apple's player in Playback settings."
        case .ksPlayer:
            engine = activeEngine.displayName
            explanation = nil
        }
        measuredSize = picture.flatMap { PlayerPlaybackPicture.valid($0) ? $0 : nil }
    }

    var summary: String {
        picture.map { "\(engine) · \($0)" } ?? engine
    }

    static func current(player: PlayerEngineKind?, owner: AnyObject?, streamID: String,
                        route: PlayerPlaybackEngineRoute?, nativeBridge: Bool,
                        picture: PlayerPlaybackPicture?) -> Self? {
        guard let player, let owner, route?.streamID == streamID else { return nil }
        return Self(activeEngine: player, streamID: streamID, route: route,
                    nativeBridge: nativeBridge, picture: picture?.size(for: owner))
    }
}

enum PlayerWindowRuntime {
    // Combined files need a proven episode interval, never the whole file's duration.
    static func minutes(duration: TimeInterval, episodeInterval: Range<TimeInterval>?, combined: Bool) -> Int? {
        let seconds: TimeInterval
        if let episodeInterval, episodeInterval.lowerBound >= 0, episodeInterval.upperBound <= duration {
            seconds = episodeInterval.upperBound - episodeInterval.lowerBound
        } else {
            guard !combined else { return nil }
            seconds = duration
        }
        guard seconds.isFinite, seconds > 0, seconds <= 43_200 * 60 else { return nil }
        return Int((seconds / 60).rounded(.up))
    }

    static func facts(details: PlayerMediaDetails?, episode: PlayerEpisodeDetails?, minutes: Int?, dock: Bool) -> [String] {
        var values = details?.year.map { [String($0)] } ?? []
        let runtime = (minutes ?? episode?.runtime ?? details?.runtime).map(PlayerMetadataTextPolicy.runtimeLabel)
        if let runtime, episode == nil { values.append(runtime) }
        if let rating = details?.rating { values.append("\(MediaRatingPolicy.displayText(rating)) IMDb") }
        if let runtime, episode != nil {
            if dock { values.append("Episode · \(runtime)") }
            else { values.insert(runtime, at: 0) }
        }
        return values
    }
}

/// A display-only snapshot. Never retain a player, delivery URL or request.
struct PlayerPlaybackDetails: Equatable {
    let signal: PlayerPictureSignal
    var engine: String { signal.engine }
    var explanation: String? { signal.explanation }
    var picture: String? { signal.picture }
    var summary: String { signal.summary }
    let window: String?
    let file: String?
    let fileSize: String?
    let version: String?
    let runtimeMinutes: Int?

    init?(activeEngine: PlayerEngineKind?, stream: StreamInfo, scope: PlaybackSessionScope,
          route: PlayerPlaybackEngineRoute?, nativeBridge: Bool, picture: CGSize?, window: CGSize?,
          version: String? = PlayerPlaybackDetails.appVersion, runtimeMinutes: Int? = nil) {
        guard let activeEngine else { return nil }
        signal = PlayerPictureSignal(activeEngine: activeEngine, streamID: stream.id, route: route,
                                     nativeBridge: nativeBridge, picture: picture)
        self.window = Self.dimensions(window, unit: "pt")
        file = Self.releaseName(stream, scope: scope)
        fileSize = (stream.sizeBytes ?? 0) >= 1_048_576 ? stream.sizeString : nil
        self.version = version
        self.runtimeMinutes = runtimeMinutes
    }

    fileprivate static func dimensions(_ size: CGSize?, unit: String?) -> String? {
        guard let size, PlayerPlaybackPicture.valid(size) else { return nil }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard let unit else { return "\(width)×\(height)" }
        return "\(width) × \(height) \(unit)"
    }

    private static let appVersion: String? = {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              !version.isEmpty else { return nil }
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }()

    // Provider-supplied text can be a path, signed URL or opaque identifier.
    // Only disclose an ordinary media leaf inside the expanded details.
    private static func releaseName(_ stream: StreamInfo, scope: PlaybackSessionScope) -> String? {
        guard scope.tracksLocalViewing, !stream.isTrustedConfiguredServerURL, stream.requestHeaders == nil else { return nil }
        let name = stream.fileName
        guard (1...180).contains(name.utf8.count), !name.hasPrefix("."), !name.contains(".."),
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || " ._-+()[]'".unicodeScalars.contains($0) }),
              !name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.count >= 24 }),
              DownloadedMediaTypePolicy.allows(fileName: name),
              !SensitiveURLQueryPolicy.containsSensitiveAssignment(in: name),
              SensitiveURLQueryPolicy.redactedBearerTokens(in: name) == name else { return nil }
        return name
    }
}
