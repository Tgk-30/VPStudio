import Foundation

/// Explicit Files selection only. Resolve a main movie before making a
/// playback request; no network fallback or menu execution.
enum NativeDiscSource {
    enum Failure: LocalizedError, Equatable, Sendable {
        case encrypted, unrecognized

        var errorDescription: String? {
            switch self {
            case .encrypted: "Protected discs can’t be played. Choose an unencrypted copy."
            case .unrecognized: "This disc structure can’t be played. Choose another copy or a video file."
            }
        }
    }

    static func prepare(_ stream: StreamInfo, under grantedRoot: URL) async throws -> StreamInfo {
        let task = Task.detached(priority: .userInitiated) {
            try open(stream, root: grantedRoot)
        }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: { task.cancel() }
    }

    private static func open(_ stream: StreamInfo, root: URL) throws -> StreamInfo {
        try Task.checkCancellation()
        let url = stream.streamURL
        guard stream.sourceInput == nil, stream.recoveryContext == nil, stream.debridService == "local",
              stream.requestHeaders?.isEmpty != false else { throw Failure.unrecognized }
        for location in [root, url] {
            guard location.isFileURL, location.host?.isEmpty != false, location.query == nil,
                  location.fragment == nil, location.user == nil, location.password == nil,
                  location.port == nil, !location.path.utf8.contains(0) else { throw Failure.unrecognized }
        }
        let grant = NativeDiscGrant(root)
        let base = root.standardizedFileURL.pathComponents
        let target = url.standardizedFileURL.pathComponents
        guard target.starts(with: base), target.count - base.count <= 128 else { throw Failure.unrecognized }
        var current = root
        try check(current, directory: target.count != base.count)
        for (i, component) in target.dropFirst(base.count).enumerated() {
            current.appendPathComponent(component)
            try check(current, directory: base.count + i + 1 < target.count)
        }
        let input: NativeDiscInput
        switch current.pathExtension.lowercased() {
        case "ssif":
            input = try NativeDiscInput(grant: grant, files: [(try NativeDiscFile(current), true)], playlist: nil)
        case "iso":
            let volume = try NativeUDFVolume(image: NativeDiscFile(current))
            try refuseProtection(volume.names([]))
            input = try title(grant: grant,
                names: { try volume.names(["BDMV"] + $0) }, file: { try volume.regular(["BDMV"] + $0) })
        case "bdmv":
            let folder = current.deletingLastPathComponent()
            guard current.lastPathComponent.lowercased() == "index.bdmv", folder.lastPathComponent.uppercased() == "BDMV",
                  target.count > base.count else { throw Failure.unrecognized }
            let tree = Folder(root: folder)
            if target.count >= base.count + 2 {
                try refuseProtection(Folder(root: folder.deletingLastPathComponent()).names([]))
            }
            input = try title(grant: grant, names: tree.names, file: tree.file)
        default: throw Failure.unrecognized
        }
        try Task.checkCancellation()
        guard let address = URL(string: "https://\(UUID().uuidString).invalid/\(UUID().uuidString)") else {
            throw Failure.unrecognized
        }
        var prepared = stream
        prepared.streamURL = address
        prepared.fileName = current.deletingPathExtension().lastPathComponent + ".m2ts"
        prepared.sizeBytes = input.length
        return prepared.withSourceInput(input)
    }

    private static func refuseProtection(_ names: [String]) throws {
        if names.contains(where: { ["AACS", "AACS2", "BDSVM"].contains($0.uppercased()) }) {
            throw Failure.encrypted
        }
    }

    private static func title(grant: NativeDiscGrant, names: ([String]) throws -> [String],
                              file: ([String]) throws -> NativeDiscFile) throws -> NativeDiscInput {
        let entries = try names([])
        try refuseProtection(entries)
        guard entries.contains("INDEX.BDMV"), entries.contains("PLAYLIST"), entries.contains("STREAM") else {
            throw Failure.unrecognized
        }
        let streamNames = Set(try names(["STREAM"]))
        let ssifNames = streamNames.contains("SSIF") ? Set(try names(["STREAM", "SSIF"])) : []
        let paths = try names(["PLAYLIST"]).filter {
            $0.utf8.count == 10 && $0.hasSuffix(".MPLS") && $0.utf8.prefix(5).allSatisfy { (48...57).contains($0) }
        }.sorted()
        guard (1...2_048).contains(paths.count) else { throw Failure.unrecognized }
        var budget = 32 * 1_024 * 1_024
        var best: NativeDiscPlaylist?
        for path in paths {
            try Task.checkCancellation()
            let f = try file(["PLAYLIST", path])
            guard f.length > 0, f.length <= 4 * 1_024 * 1_024 else { continue }
            budget -= Int(f.length)
            guard budget >= 0 else { throw Failure.unrecognized }
            let data = try f.read(at: 0, count: Int(f.length))
            guard let list = try? NativeDiscPlaylist(data),
                  list.ticks > (best?.ticks ?? 0) || (list.ticks == best?.ticks && !list.companions.isEmpty
                      && best?.companions.isEmpty == true),
                  list.items.allSatisfy({ streamNames.contains($0.clip + ".M2TS") || ssifNames.contains($0.clip + ".SSIF") })
            else { continue }
            best = list
        }
        guard let best else { throw Failure.unrecognized }
        var files = [String: (NativeDiscFile, Bool)]()
        let clips = try best.items.map { item -> (NativeDiscFile, Bool) in
            try Task.checkCancellation()
            if let cached = files[item.clip] { return cached }
            let base = item.clip + ".M2TS"
            let clip: (NativeDiscFile, Bool)
            if streamNames.contains(base) { clip = (try file(["STREAM", base]), false) }
            else { clip = (try file(["STREAM", "SSIF", item.clip + ".SSIF"]), true) }
            files[item.clip] = clip
            return clip
        }
        var additional = [Int: NativeDiscFile]()
        var inspected = [String: NativeDiscFile]()
        let hasSSIF = best.items.contains { ssifNames.contains($0.clip + ".SSIF") }
        for (i, item) in best.items.enumerated() {
            try Task.checkCancellation()
            let path: [String]
            if let view = best.companions[i], streamNames.contains(view.clip + ".M2TS") {
                path = ["STREAM", view.clip + ".M2TS"]
            } else if ssifNames.contains(item.clip + ".SSIF") {
                path = ["STREAM", "SSIF", item.clip + ".SSIF"]
            } else { continue }
            let key = path.joined(separator: "/")
            if let existing = inspected[key] { additional[i] = existing; continue }
            do {
                let companion = try file(path)
                try companion.inspectTransport()
                additional[i] = companion
                inspected[key] = companion
            } catch Failure.unrecognized {
                // Missing/malformed optional view: keep a valid base path.
                // In particular, do NOT catch .encrypted here.
                continue
            }
        }
        return try NativeDiscInput(grant: grant, files: clips, playlist: best,
                                   hasSeparateView: hasSSIF || !best.companions.isEmpty, companions: additional)
    }

    private static func check(_ url: URL, directory: Bool) throws {
        let v = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey, .isRegularFileKey,
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard v.isSymbolicLink != true, v.isAliasFile != true,
              (directory ? v.isDirectory : v.isRegularFile) == true else { throw Failure.unrecognized }
        if NetworkModeState.shared.mode == .offline, v.isUbiquitousItem == true,
           v.ubiquitousItemDownloadingStatus == .notDownloaded { throw Failure.unrecognized }
    }

    /// Case-insensitive lookup of a fixed set of disc components. Never
    /// derive a filesystem path from a title, label or arbitrary file text.
    private final class Folder {
        let root: URL
        private var cache = [URL: [String: String]]()
        init(root: URL) { self.root = root }

        private func children(_ directory: URL) throws -> [String: String] {
            if let result = cache[directory] { return result }
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            guard names.count <= 65_536 else { throw Failure.unrecognized }
            var result: [String: String] = [:]
            for name in names where name.utf8.allSatisfy({ (32...126).contains($0) }) {
                guard result.updateValue(name, forKey: name.uppercased()) == nil else { throw Failure.unrecognized }
            }
            cache[directory] = result
            return result
        }

        private func resolve(_ components: [String], directory: Bool) throws -> URL {
            var url = root
            for (index, name) in components.enumerated() {
                guard let next = try children(url)[name], next != ".", next != "..", !next.contains("/") else {
                    throw Failure.unrecognized
                }
                url.appendPathComponent(next)
                try check(url, directory: directory || index + 1 < components.count)
            }
            return url
        }

        func names(_ path: [String]) throws -> [String] {
            Array(try children(resolve(path, directory: true)).keys)
        }

        func file(_ path: [String]) throws -> NativeDiscFile {
            try NativeDiscFile(resolve(path, directory: false))
        }
    }
}
