import Foundation
import Observation

/// Retain the *picked parent*, not just the file opened under it. The browser
/// may be dismantled while the player is still using that directory grant.
final class SourceFileAccess: Sendable {
    let root: URL
    private let scoped: Bool

    init(_ root: URL) throws {
        guard root.isFileURL, root.host?.isEmpty != false else { throw SourceIssue.permission }
        self.root = root
        scoped = root.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { root.stopAccessingSecurityScopedResource() }
    }

    @MainActor
    func retainForPlayback(in appState: AppState, id: UUID) {
        guard appState.activePlayerSession?.id == id else { return }
        withObservationTracking {
            _ = appState.activePlayerSession
        } onChange: { [weak appState, self] in
            Task { @MainActor [weak appState] in
                if let appState { retainForPlayback(in: appState, id: id) }
            }
        }
    }
}

struct SourcePlayback: Sendable {
    var request: PlayerSessionRequest
    var access: SourceFileAccess?
    var reporter: ServerCheckpointSink?

    /// Right after the player session of `request` has begun.
    @MainActor func attach(to appState: AppState) {
        access?.retainForPlayback(in: appState, id: request.id)
        if let reporter { ServerWatchReporter(reporter: reporter).start(in: appState, id: request.id) }
    }

    static func prepare(stream: StreamInfo, source: MediaSource, item: SourceItem,
                        store: MediaSourceStore, access: SourceFileAccess? = nil,
                        server: ServerLibrary? = nil) async throws -> Self {
        let mediaID = source.mediaID(for: item.id)
        let authority = try await store.database.playbackTrackingAuthority()
        let history = authority == nil ? nil : try await store.database.fetchWatchHistory(mediaId: mediaID)
        if source.kind != .file && source.kind != .folder {
            guard let input = stream.sourceInput as? SourceRangeInput else { throw SourceIssue.unsupported }
            try input.bind(to: source, store: store)
        }
        var request = PlayerSessionRequest(stream: stream, mediaTitle: item.name, mediaId: mediaID)
        request.playbackScope = .downloadsOnly
        if let history, let resume = WatchProgressResumePolicy.resumeTime(for: history), history.duration > resume {
            request.initialDownloadedStart = .offerResume(time: resume, duration: history.duration)
        } else if history == nil, authority != nil, let video = item.media,
                  let resume = video.resume, let duration = video.duration, resume.isFinite, duration.isFinite,
                  resume >= WatchProgressResumePolicy.minimumResumeSeconds, duration > resume,
                  resume / duration < PlayerWatchProgressPolicy.completionThreshold {
            request.initialDownloadedStart = .offerResume(time: resume, duration: duration)
        } else {
            request.initialDownloadedStart = .beginning
        }
        var result = Self(request: request, access: access)
        if let server, let video = item.media, let authority {
            result.reporter = ServerCheckpointSink(library: server, video: video, source: source, store: store,
                                                   authority: authority, request: request)
        }
        return result
    }
}

/// All provider I/O (including bookmark resolution and resource values) runs
/// away from the main actor. No stored path fallback if a grant expires.
actor SystemFileSource {
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey,
        .fileSizeKey, .contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
    ]

    typealias DiscPreparer = @Sendable (StreamInfo, URL) async throws -> StreamInfo
    private let store: MediaSourceStore
    private let prepareDisc: DiscPreparer

    init(store: MediaSourceStore, prepareDisc: @escaping DiscPreparer = {
        try await NativeDiscSource.prepare($0, under: $1)
    }) {
        self.store = store
        self.prepareDisc = prepareDisc
    }

    func save(_ selection: URL) async throws -> MediaSource {
        let access = try SourceFileAccess(selection)
        defer { withExtendedLifetime(access) {} }
        let item = try Self.inspect(selection, path: "")
        if !item.isFolder, item.name.lowercased() == "index.bdmv" { throw SourceIssue.discFolder }
        guard item.isFolder || item.playable else { throw SourceIssue.unsupported }
        let bookmark = try selection.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                                   relativeTo: nil)
        let source = MediaSource(id: UUID().uuidString, kind: item.isFolder ? .folder : .file,
                                 name: item.name, address: nil, bookmark: bookmark, requiresAccount: false)
        try await store.add(source)
        return source
    }

    private func resolve(_ source: MediaSource) async throws -> SourceFileAccess {
        let source = try await store.requireSaved(source)
        guard let bookmark = source.bookmark, source.kind == .file || source.kind == .folder else {
            throw SourceIssue.permission
        }
        var stale = false
        guard let root = try? URL(resolvingBookmarkData: bookmark, options: .withoutUI,
                                  relativeTo: nil, bookmarkDataIsStale: &stale) else { throw SourceIssue.permission }
        let access = try SourceFileAccess(root)
        if stale {
            let refreshed = try root.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                                  relativeTo: nil)
            try await store.refreshBookmark(refreshed, for: source)
        }
        return access
    }

    private static func inspect(_ url: URL, path: String) throws -> SourceItem {
        let values = try url.resourceValues(forKeys: keys)
        guard values.isSymbolicLink != true, values.isAliasFile != true,
              values.isDirectory == true || values.isRegularFile == true else { throw SourceIssue.unsupported }
        if NetworkModeState.shared.mode == .offline, values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus == .notDownloaded { throw SourceIssue.offline }
        let ext = url.pathExtension.lowercased()
        let disc = values.isRegularFile == true && (ext == "iso" || ext == "ssif" ||
            (!path.isEmpty && url.lastPathComponent.lowercased() == "index.bdmv"))
        return SourceItem(id: path, name: url.lastPathComponent, isFolder: values.isDirectory == true,
                          size: values.isDirectory == true ? nil : values.fileSize.map(Int64.init),
                          modified: values.contentModificationDate, isFileDisc: disc)
    }

    private static func resolveChild(_ path: String, under root: URL) throws -> (URL, SourceItem) {
        var url = root
        var item = try inspect(url, path: "")
        if !path.isEmpty {
            for component in path.components(separatedBy: "/") {
                guard item.isFolder, SourceItem.isLeaf(component) else { throw SourceIssue.permission }
                url.appendPathComponent(component)
                item = try inspect(url, path: path)
            }
        }
        return (url, item)
    }

    func contents(_ source: MediaSource, path: String) async throws -> [SourceItem] {
        let access = try await resolve(source)
        defer { withExtendedLifetime(access) {} }
        let (url, item) = try Self.resolveChild(path, under: access.root)
        guard item.isFolder else {
            guard path.isEmpty, source.kind == .file else { throw SourceIssue.missing }
            return [item]
        }
        guard source.kind == .folder else { throw SourceIssue.changed }
        return try Self.children(at: url, path: path)
    }

    /// One saved film, with the reason when it can't be opened.
    func item(_ source: MediaSource, path: String) async throws -> SourceItem {
        let access = try await resolve(source)
        defer { withExtendedLifetime(access) {} }
        return try Self.resolveChild(path, under: access.root).1
    }

    private static func children(at url: URL, path: String) throws -> [SourceItem] {
        var listingError: Error?
        guard let children = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(Self.keys),
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles], errorHandler: { _, error in
                listingError = error
                return false
            }) else { throw SourceIssue.permission }
        var items = [SourceItem]()
        for case let child as URL in children {
            try Task.checkCancellation()
            guard items.count < 100_000 else { throw SourceIssue.tooLarge }
            let name = child.lastPathComponent
            guard SourceItem.isLeaf(name) else { continue }
            let id = path.isEmpty ? name : path + "/" + name
            if let info = try? Self.inspect(child, path: id) { items.append(info) }
        }
        if let listingError { throw listingError }
        return items
    }

    func open(_ source: MediaSource, item: SourceItem) async throws -> SourcePlayback {
        let access = try await resolve(source)
        let (url, current) = try Self.resolveChild(item.id, under: access.root)
        guard current.playable, current == item, (source.kind == .file) == item.id.isEmpty else {
            throw SourceIssue.changed
        }
        var stream = StreamInfo(streamURL: url, quality: .unknown, codec: .unknown, audio: .unknown,
                                source: .unknown, hdr: .sdr, fileName: current.name, sizeBytes: current.size,
                                debridService: "local")
        guard PlayerStreamURLPolicy.isLaunchable(stream) else { throw SourceIssue.missing }
        if current.isFileDisc {
            try Task.checkCancellation()
            stream = try await prepareDisc(stream, access.root)
            try Task.checkCancellation()
            guard stream.sourceInput != nil, PlayerStreamURLPolicy.isLaunchable(stream) else {
                throw NativeDiscSource.Failure.unrecognized
            }
        }
        return try await SourcePlayback.prepare(stream: stream, source: source, item: current,
                                               store: store, access: access)
    }
}
