import Foundation
import CoreGraphics
import ImageIO
import os
#if os(visionOS)
import RealityKit
#endif

private final class EnvironmentCatalogRemoteSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(EnvironmentCatalogManager.validatedRemoteRedirectRequest(request))
    }
}

/// `FileManager` documents its shared operations as thread-safe but does not yet
/// conform to `Sendable`. The catalog's mutation closure crosses from this actor
/// into `DataMutationGate`, so carry the injected instance through an explicit,
/// narrowly-scoped unchecked wrapper.
private final class EnvironmentCatalogSendableFileManager: @unchecked Sendable {
    let value: FileManager

    init(_ value: FileManager) {
        self.value = value
    }
}

/// Fixed-size staging buffer used by the production remote environment
/// downloader. A response-controlled Content-Length never influences this
/// allocation; bytes are flushed to disk as bounded chunks.
struct EnvironmentRemoteStreamAccumulator {
    static let productionFlushByteCount = 64 * 1_024

    private let maximumByteCount: Int
    private let flushByteCount: Int
    private var pending = Data()
    private(set) var totalByteCount = 0
    private(set) var maximumObservedBufferedByteCount = 0

    init(
        maximumByteCount: Int = EnvironmentImportValidationPolicy.maxFileSizeBytes,
        flushByteCount: Int = productionFlushByteCount
    ) {
        self.maximumByteCount = max(0, maximumByteCount)
        self.flushByteCount = max(1, flushByteCount)
        pending.reserveCapacity(self.flushByteCount)
    }

    mutating func append(_ byte: UInt8) throws -> Data? {
        guard totalByteCount < maximumByteCount else {
            throw EnvironmentCatalogError.unsupportedFileType
        }
        totalByteCount += 1
        pending.append(byte)
        maximumObservedBufferedByteCount = max(maximumObservedBufferedByteCount, pending.count)

        guard pending.count >= flushByteCount else { return nil }
        let chunk = pending
        pending = Data()
        pending.reserveCapacity(flushByteCount)
        return chunk
    }

    mutating func finish() -> Data {
        let chunk = pending
        pending = Data()
        return chunk
    }
}

/// A managed file can be absent, invalid, or merely impossible to inspect at
/// this instant (for example while protected storage is unavailable). Catalog
/// pruning is destructive, so only the first two states authorize deletion.
enum EnvironmentManagedFileAvailability: Equatable, Sendable {
    case available
    case confirmedUnavailable
    case inspectionUnavailable
}

enum EnvironmentAssetAccess: Equatable, Sendable {
    case available(URL)
    case missing
    case temporarilyUnavailable

    var url: URL? {
        guard case .available(let url) = self else { return nil }
        return url
    }
}

enum EnvironmentCatalogError: LocalizedError {
    case unsupportedFileType
    case missingFile
    case invalidAsset
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFileType:
            return "Unsupported environment file type. Use \(EnvironmentImportValidationPolicy.supportedExtensionDisplayList) files."
        case .missingFile:
            return "Selected environment file could not be read."
        case .invalidAsset:
            return "Environment file could not be loaded by RealityKit."
        case .downloadFailed(let reason):
            return "Environment download failed: \(reason)"
        }
    }
}

actor EnvironmentCatalogManager {
    typealias RemoteFileFetcher = @Sendable (URL, URL) async throws -> URLResponse
    typealias ManagedFileInspector = @Sendable (URL) -> EnvironmentManagedFileAvailability
    private static let logger = Logger(subsystem: "com.vpstudio", category: "environment-catalog")
    private static let defaultRemoteSessionDelegate = EnvironmentCatalogRemoteSessionDelegate()
    private static let defaultRemoteSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.environments)
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        return URLSession(
            configuration: configuration,
            delegate: defaultRemoteSessionDelegate,
            delegateQueue: nil
        )
    }()

    private let database: DatabaseManager
    private let fileManager: FileManager
    private let sendableFileManager: EnvironmentCatalogSendableFileManager
    private nonisolated let environmentsDirectory: URL
    private let assetValidator: @Sendable (URL) async -> Bool
    private let remoteFileFetcher: RemoteFileFetcher
    private let managedFileInspector: ManagedFileInspector
    private let modelThumbnailProvider: EnvironmentModelThumbnailProviding
    private let mutationGate: DataMutationGate?
    private let mutationGeneration: UInt64?

    private struct CuratedInstallKey: Hashable, Sendable {
        let name: String
        let attribution: String
    }

    private struct CuratedInstall {
        let id: UUID
        let worker: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<EnvironmentAsset, any Error>]
    }

    private var curatedInstalls: [CuratedInstallKey: CuratedInstall] = [:]

    private static let supportedExtensions: Set<String> = EnvironmentImportValidationPolicy.supportedExtensions

    private static let hdriExtensions: Set<String> = EnvironmentImportValidationPolicy.hdriExtensions
    private static let maximumEnvironmentDisplayNameLength = 80
    private static let fallbackImportedEnvironmentName = "Imported Environment"

    /// Largest side, in points, of the preview thumbnail generated for imported
    /// model environments (`.usdz` / `.reality`). Sized for the picker row, not the
    /// immersive scene.
    private static let importedModelThumbnailMaximumDimension: CGFloat = 512

    /// Default model-thumbnail provider: QuickLook where available, otherwise a
    /// no-op so non-visionOS host/tooling builds still compile and imports degrade
    /// gracefully to the generic placeholder.
    private static var defaultModelThumbnailProvider: EnvironmentModelThumbnailProviding {
        #if canImport(QuickLookThumbnailing)
        QuickLookModelThumbnailProvider()
        #else
        NoopEnvironmentModelThumbnailProvider()
        #endif
    }

    /// Stable id for the bundled SkyDome environment shipped in `Resources/Environments`:
    /// a stone terrace above a sea of clouds at dusk, built with
    /// `tools/environments/sky_dome.py`. Used by `bootstrapCuratedAssets()` so a fresh
    /// install has at least one activatable immersive environment out of the box.
    static let bundledSkyDomeID = "builtin-skydome"

    /// `bundle://` path for the bundled SkyDome USDZ. `.process("Resources")` flattens
    /// nested resource directories, so the asset lands at the bundle root (no subdirectory)
    /// — matching how `urlInResourceBundle(relativePath:)` resolves it.
    static let bundledSkyDomeAssetPath = "bundle://SkyDome.usdz"
    static let bundledSkyDomePreviewPath = "bundle://SkyDomePreview.png"

    /// A cosy cabin living room at dusk, built and light-baked with
    /// `tools/environments/lakeside_cabin.py`. The `Screen` mesh carries the video.
    static let bundledLakesideCabinID = "builtin-lakeside-cabin"
    static let bundledLakesideCabinAssetPath = "bundle://LakesideCabin.usdz"
    static let bundledLakesideCabinPreviewPath = "bundle://LakesideCabinPreview.jpg"

    /// A modern apartment high above a city at night, built and light-baked with
    /// `tools/environments/skyline_loft.py`. The `Screen` mesh carries the video.
    static let bundledSkylineLoftID = "builtin-skyline-loft"
    static let bundledSkylineLoftAssetPath = "bundle://SkylineLoft.usdz"
    static let bundledSkylineLoftPreviewPath = "bundle://SkylineLoftPreview.jpg"

    /// A windowless game room with acoustic panels, LED coves and wall speakers, built
    /// and light-baked with `tools/environments/game_room.py`.
    static let bundledGameRoomID = "builtin-game-room"
    static let bundledGameRoomAssetPath = "bundle://GameRoom.usdz"
    static let bundledGameRoomPreviewPath = "bundle://GameRoomPreview.jpg"

    /// A snowy bay, decorated fir and stone hearth, built and light-baked with
    /// `tools/environments/christmas_room.py`.
    static let bundledChristmasRoomID = "builtin-christmas-room"
    static let bundledChristmasRoomAssetPath = "bundle://ChristmasRoom.usdz"
    static let bundledChristmasRoomPreviewPath = "bundle://ChristmasRoomPreview.jpg"

    /// The picture alone in black, over a dark floor that catches its glow, built with
    /// `tools/environments/void.py`.
    static let bundledVoidID = "builtin-void"
    static let bundledVoidAssetPath = "bundle://Void.usdz"
    static let bundledVoidPreviewPath = "bundle://VoidPreview.jpg"

    /// A small observation deck in orbit under a starfield, with a planet beside the
    /// screen, built with `tools/environments/space_deck.py`.
    static let bundledSpaceDeckID = "builtin-space-deck"
    static let bundledSpaceDeckAssetPath = "bundle://SpaceDeck.usdz"
    static let bundledSpaceDeckPreviewPath = "bundle://SpaceDeckPreview.jpg"

    private static let curatedDefaults: [EnvironmentAsset] = [
        EnvironmentAsset(
            id: bundledSkyDomeID,
            name: "Sky Dome",
            sourceType: .bundled,
            assetPath: bundledSkyDomeAssetPath,
            thumbnailPath: nil,
            licenseName: "VPStudio original",
            sourceAttributionURL: nil,
            previewImagePath: bundledSkyDomePreviewPath,
            hdriYawOffset: nil,
            // Resolves the neutral/cinema mood so genre auto-suggestion always has a
            // concrete installed environment to fall back to on a fresh install.
            environmentTag: GenreEnvironmentSuggestionPolicy.neutralDefault.matchKey,
            isActive: false
        ),
        EnvironmentAsset(
            id: bundledLakesideCabinID,
            name: "Lakeside Cabin",
            sourceType: .bundled,
            assetPath: bundledLakesideCabinAssetPath,
            thumbnailPath: nil,
            licenseName: "VPStudio original",
            sourceAttributionURL: nil,
            previewImagePath: bundledLakesideCabinPreviewPath,
            hdriYawOffset: nil,
            environmentTag: GenreEnvironmentSuggestionPolicy.chill.matchKey,
            isActive: false
        ),
        EnvironmentAsset(
            id: bundledSkylineLoftID,
            name: "Skyline Loft",
            sourceType: .bundled,
            assetPath: bundledSkylineLoftAssetPath,
            thumbnailPath: nil,
            licenseName: "VPStudio original",
            sourceAttributionURL: nil,
            previewImagePath: bundledSkylineLoftPreviewPath,
            hdriYawOffset: nil,
            // Night city: crime, thrillers and mysteries.
            environmentTag: GenreEnvironmentSuggestionPolicy.mystery.matchKey,
            isActive: false
        ),
        EnvironmentAsset(
            id: bundledGameRoomID,
            name: "Game Room",
            sourceType: .bundled,
            assetPath: bundledGameRoomAssetPath,
            thumbnailPath: nil,
            licenseName: "VPStudio original",
            sourceAttributionURL: nil,
            previewImagePath: bundledGameRoomPreviewPath,
            hdriYawOffset: nil,
            environmentTag: GenreEnvironmentSuggestionPolicy.action.matchKey,
            isActive: false
        ),
        EnvironmentAsset(
            id: bundledChristmasRoomID,
            name: "Christmas Room",
            sourceType: .bundled,
            assetPath: bundledChristmasRoomAssetPath,
            thumbnailPath: nil,
            licenseName: "VPStudio original",
            sourceAttributionURL: nil,
            previewImagePath: bundledChristmasRoomPreviewPath,
            hdriYawOffset: nil,
            // Seasonal rooms are chosen explicitly, never inferred from a genre.
            environmentTag: nil,
            isActive: false
        ),
        EnvironmentAsset(
            id: bundledVoidID,
            name: "Void",
            sourceType: .bundled,
            assetPath: bundledVoidAssetPath,
            thumbnailPath: nil,
            licenseName: "VPStudio original",
            sourceAttributionURL: nil,
            previewImagePath: bundledVoidPreviewPath,
            hdriYawOffset: nil,
            // Picked deliberately, never suggested: as the Smart Room match
            // for Drama it opened a black void for every drama and saved it.
            environmentTag: nil,
            isActive: false
        ),
        EnvironmentAsset(
            id: bundledSpaceDeckID,
            name: "Space",
            sourceType: .bundled,
            assetPath: bundledSpaceDeckAssetPath,
            thumbnailPath: nil,
            licenseName: "VPStudio original",
            sourceAttributionURL: nil,
            previewImagePath: bundledSpaceDeckPreviewPath,
            hdriYawOffset: nil,
            environmentTag: GenreEnvironmentSuggestionPolicy.scifi.matchKey,
            isActive: false
        ),
    ]

    /// Validated URL from a hardcoded string.
    private static func presetURL(_ string: String) -> URL? {
        guard let url = EnvironmentURLPolicy.webURL(from: string, requiresHTTPS: true) else {
            logger.error("Invalid hardcoded preset URL: \(string, privacy: .private)")
            return nil
        }
        return url
    }

    private static func preset(
        id: String,
        name: String,
        description: String,
        provider: CuratedEnvironmentProvider,
        downloadURLString: String,
        sourceAttributionURL: String,
        licenseName: String,
        defaultHdriYawOffset: Float? = nil,
        defaultEnvironmentTag: String? = nil
    ) -> CuratedEnvironmentPreset? {
        guard let downloadURL = presetURL(downloadURLString) else { return nil }
        return CuratedEnvironmentPreset(
            id: id,
            name: name,
            description: description,
            provider: provider,
            downloadURL: downloadURL,
            sourceAttributionURL: sourceAttributionURL,
            licenseName: licenseName,
            defaultHdriYawOffset: defaultHdriYawOffset,
            defaultEnvironmentTag: defaultEnvironmentTag
        )
    }

    private static let curatedRemotePresets: [CuratedEnvironmentPreset] = [
        preset(
            id: "polyhaven-pretville-cinema",
            name: "Pretville Cinema",
            description: "Vintage cinema interior with warm projection lighting. CC0 HDRI panorama.",
            provider: .polyHaven,
            downloadURLString: "https://dl.polyhaven.org/file/ph-assets/HDRIs/hdr/4k/pretville_cinema_4k.hdr",
            sourceAttributionURL: "https://polyhaven.com/a/pretville_cinema",
            licenseName: "CC0 1.0 Universal",
            defaultEnvironmentTag: GenreEnvironmentSuggestionPolicy.neutralDefault.matchKey
        ),
        preset(
            id: "polyhaven-cinema-hall",
            name: "Cinema Hall",
            description: "Grand cinema auditorium with atmospheric house lights. CC0 HDRI panorama.",
            provider: .polyHaven,
            downloadURLString: "https://dl.polyhaven.org/file/ph-assets/HDRIs/hdr/4k/cinema_hall_4k.hdr",
            sourceAttributionURL: "https://polyhaven.com/a/cinema_hall",
            licenseName: "CC0 1.0 Universal",
            defaultEnvironmentTag: GenreEnvironmentSuggestionPolicy.neutralDefault.matchKey
        ),
    ].compactMap { $0 }

    private static let builtInImmersiveSpaces: Set<String> = []

    nonisolated static var onlinePresets: [CuratedEnvironmentPreset] {
        curatedRemotePresets
    }

    nonisolated var managedImportedAssetsDirectory: URL {
        environmentsDirectory
    }

    private static func defaultRemoteFileFetcher(url: URL, destinationURL: URL) async throws -> URLResponse {
        let (bytes, response) = try await defaultRemoteSession.bytes(from: url)
        try rejectOversizeRemoteResponse(response)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw EnvironmentCatalogError.downloadFailed("HTTP \(httpResponse.statusCode)")
        }

        guard FileManager.default.createFile(atPath: destinationURL.path, contents: nil) else {
            throw EnvironmentCatalogError.downloadFailed("Unable to create a temporary download file.")
        }

        do {
            let fileHandle = try FileHandle(forWritingTo: destinationURL)
            defer { try? fileHandle.close() }

            var accumulator = EnvironmentRemoteStreamAccumulator()
            for try await byte in bytes {
                try Task.checkCancellation()
                if let chunk = try accumulator.append(byte) {
                    try fileHandle.write(contentsOf: chunk)
                }
            }
            let finalChunk = accumulator.finish()
            if !finalChunk.isEmpty {
                try fileHandle.write(contentsOf: finalChunk)
            }
            try fileHandle.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            throw error
        }
        return response
    }

    init(
        database: DatabaseManager,
        fileManager: FileManager = .default,
        environmentsDirectory: URL? = nil,
        assetValidator: (@Sendable (URL) async -> Bool)? = nil,
        remoteFileFetcher: RemoteFileFetcher? = nil,
        managedFileInspector: ManagedFileInspector? = nil,
        modelThumbnailProvider: EnvironmentModelThumbnailProviding? = nil,
        mutationGate: DataMutationGate? = nil,
        mutationGeneration: UInt64? = nil
    ) {
        self.database = database
        self.fileManager = fileManager
        self.sendableFileManager = EnvironmentCatalogSendableFileManager(fileManager)
        self.assetValidator = assetValidator ?? Self.defaultAssetValidator
        self.remoteFileFetcher = remoteFileFetcher ?? Self.defaultRemoteFileFetcher
        self.managedFileInspector = managedFileInspector ?? Self.inspectManagedFileAvailability
        self.modelThumbnailProvider = modelThumbnailProvider ?? Self.defaultModelThumbnailProvider
        self.mutationGate = mutationGate
        self.mutationGeneration = mutationGeneration

        if let environmentsDirectory {
            self.environmentsDirectory = environmentsDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.environmentsDirectory = appSupport
                .appendingPathComponent("VPStudio", isDirectory: true)
                .appendingPathComponent("Environments", isDirectory: true)
        }
    }

    func bootstrapCuratedAssets() async throws {
        var existing = try await database.fetchEnvironmentAssets()
        let curatedIDs = Set(Self.curatedDefaults.map(\.id))

        // Remove bundled assets that are no longer in the curated catalog.
        for staleBundled in existing where staleBundled.sourceType == .bundled && !curatedIDs.contains(staleBundled.id) {
            try await deleteAsset(id: staleBundled.id)
        }

        // Remove imported assets whose backing files have been deleted —
        // e.g. after an app reinstall, Application Support wipe, or manual
        // deletion. Without this, the environment list shows orphaned entries
        // that open a blank immersive space.
        existing = try await database.fetchEnvironmentAssets()
        try await pruneUnavailableImportedAssets(from: existing)

        existing = try await database.fetchEnvironmentAssets()
        let existingByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })

        for curated in Self.curatedDefaults {
            if let current = existingByID[curated.id] {
                if current.sourceType != .bundled
                    || current.assetPath != curated.assetPath
                    || current.licenseName != curated.licenseName
                    || current.sourceAttributionURL != curated.sourceAttributionURL
                    || current.previewImagePath != curated.previewImagePath
                    || current.environmentTag != curated.environmentTag {
                    var updated = current
                    updated.sourceType = .bundled
                    updated.assetPath = curated.assetPath
                    updated.licenseName = curated.licenseName
                    updated.sourceAttributionURL = curated.sourceAttributionURL
                    updated.previewImagePath = curated.previewImagePath
                    updated.environmentTag = curated.environmentTag
                    let assetToSave = updated
                    try await withMutationPermit {
                        try await self.database.saveEnvironmentAsset(assetToSave)
                    }
                }
            } else {
                try await withMutationPermit {
                    try await self.database.saveEnvironmentAsset(curated)
                }
            }
        }

        existing = try await database.fetchEnvironmentAssets()
        let preferredEnvironmentID = try await database.getSetting(key: SettingsKeys.preferredEnvironment)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPreferredEnvironment = preferredEnvironmentID.map { preferredID in
            !preferredID.isEmpty && existing.contains { $0.id == preferredID }
        } ?? false
        if preferredEnvironmentID?.isEmpty == false, !hasPreferredEnvironment {
            try await withMutationPermit {
                try await self.database.setSetting(key: SettingsKeys.preferredEnvironment, value: nil)
            }
        }
        if !hasPreferredEnvironment,
           existing.contains(where: { $0.id == Self.bundledSkyDomeID && $0.isActive }) {
            try await withMutationPermit {
                try await self.database.clearActiveEnvironmentAsset()
            }
        }

        // Backfill yaw offsets for any HDRI assets that were imported before
        // the analyzer was added (hdriYawOffset == nil).
        existing = try await database.fetchEnvironmentAssets()
        for asset in existing where asset.hdriYawOffset == nil {
            let ext = URL(fileURLWithPath: asset.assetPath).pathExtension.lowercased()
            guard Self.hdriExtensions.contains(ext) else { continue }
            guard let fileURL = managedImportedAssetURL(for: asset) else { continue }
            guard Self.isImportableRegularFile(fileURL) else { continue }
            let resolvedYawOffset = Self.resolveHdriYawOffset(
                from: await HDRIOrientationAnalyzer.detectScreenYaw(at: fileURL)
            )
            var updated = asset
            updated.hdriYawOffset = resolvedYawOffset
            let assetToSave = updated
            try await withMutationPermit {
                try await self.database.saveEnvironmentAsset(assetToSave)
            }
        }

        notifyEnvironmentsChanged()
    }

    func fetchAssets() async throws -> [EnvironmentAsset] {
        try await pruneUnavailableImportedAssets()
        return try await database.fetchEnvironmentAssets()
    }

    func activeAsset() async throws -> EnvironmentAsset? {
        try await pruneUnavailableImportedAssets()
        return try await database.fetchActiveEnvironmentAsset()
    }

    /// Returns the first installed asset whose `environmentTag` matches `tag`
    /// (case-insensitive), or `nil` if none is tagged. Used by genre-based
    /// auto-suggestion to resolve a mood to a concrete environment.
    func asset(matchingTag tag: String) async throws -> EnvironmentAsset? {
        guard let normalized = GenreEnvironmentSuggestionPolicy.normalizedEnvironmentTag(tag) else {
            return nil
        }
        guard !normalized.isEmpty else { return nil }
        try await pruneUnavailableImportedAssets()
        let assets = try await database.fetchEnvironmentAssets()
        return assets.first {
            GenreEnvironmentSuggestionPolicy.normalizedEnvironmentTag($0.environmentTag) == normalized
        }
    }

    @discardableResult
    func activateAsset(id: String, canCommitSelection: (@MainActor @Sendable () -> Bool)? = nil) async throws -> Bool {
        try Task.checkCancellation()
        try await pruneUnavailableImportedAssets()
        // Never activate an asset whose backing resource cannot be resolved — a
        // bundled asset with a missing resource or an imported file that has gone
        // away would otherwise blank the environment. Keeping the current
        // selection intact is the safe, defensive behavior.
        guard let asset = try await database.fetchEnvironmentAssets().first(where: { $0.id == id }),
              resolvedAssetURL(for: asset) != nil else {
            return false
        }
        let didActivate = try await withMutationPermit {
            try Task.checkCancellation()
            if let canCommitSelection, await !canCommitSelection() { return false }
            try Task.checkCancellation()
            return try await self.database.saveEnvironmentSelection(assetID: id)
        }
        guard didActivate else { return false }
        notifyEnvironmentsChanged()
        return true
    }

    func clearActiveAsset() async throws {
        _ = try await withMutationPermit {
            try await self.database.saveEnvironmentSelection(assetID: nil)
        }
        notifyEnvironmentsChanged()
    }

    func renameImportedAsset(id: String, expectedName: String, name: String) async throws -> EnvironmentAsset {
        let renamed = try await withMutationPermit {
            try Task.checkCancellation()
            return try await self.database.renameImportedEnvironmentAsset(id: id, expectedName: expectedName, name: name)
        }
        guard let renamed else { throw EnvironmentRenamePolicy.Failure.changedRoom }
        notifyEnvironmentsChanged()
        return renamed
    }

    func importEnvironment(from sourceURL: URL, beforeCommit: (@Sendable () async throws -> Void)? = nil) async throws -> EnvironmentAsset {
        try Task.checkCancellation()
        guard sourceURL.isFileURL else {
            throw EnvironmentCatalogError.missingFile
        }

        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw EnvironmentCatalogError.missingFile
        }

        guard Self.isImportableRegularFile(sourceURL) else {
            throw EnvironmentCatalogError.missingFile
        }

        let originalExt = sourceURL.pathExtension
        let normalizedExt = originalExt.lowercased()
        try Self.validateExtension(normalizedExt)
        try Self.validateFileSize(at: sourceURL)

        let isValid = await assetValidator(sourceURL)
        try Task.checkCancellation()
        guard isValid else {
            throw EnvironmentCatalogError.invalidAsset
        }

        return try await persistImportedAsset(
            sourceURL: sourceURL,
            extension: originalExt,
            preferredName: nil,
            licenseName: "User Imported",
            sourceAttributionURL: nil,
            previewImagePath: nil,
            beforeCommit: beforeCommit
        )
    }

    func importCuratedPreset(_ preset: CuratedEnvironmentPreset) async throws -> EnvironmentAsset {
        let key = CuratedInstallKey(name: preset.name, attribution: preset.sourceAttributionURL)
        let waiter = UUID()
        let asset: EnvironmentAsset = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                // Multiple windows can offer Install for the same preset.
                // Claim the install before its first database or network await.
                if curatedInstalls[key] != nil {
                    curatedInstalls[key]?.waiters[waiter] = continuation
                } else {
                    startCuratedInstall(preset, key: key, waiters: [waiter: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancelCuratedInstallWaiter(waiter, key: key) }
        }
        try Task.checkCancellation()
        return asset
    }

    private func startCuratedInstall(_ preset: CuratedEnvironmentPreset, key: CuratedInstallKey,
                                     waiters: [UUID: CheckedContinuation<EnvironmentAsset, any Error>]) {
        let id = UUID()
        let worker = Task {
            let result: Result<EnvironmentAsset, any Error>
            do { result = .success(try await performCuratedInstall(preset)) }
            catch { result = .failure(error) }
            finishCuratedInstall(preset, key: key, id: id, result: result)
        }
        curatedInstalls[key] = CuratedInstall(id: id, worker: worker, waiters: waiters)
    }

    private func cancelCuratedInstallWaiter(_ waiter: UUID, key: CuratedInstallKey) {
        guard let continuation = curatedInstalls[key]?.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if let install = curatedInstalls[key], install.waiters.isEmpty {
            install.worker.cancel()
        }
    }

    private func finishCuratedInstall(_ preset: CuratedEnvironmentPreset, key: CuratedInstallKey, id: UUID,
                                      result: Result<EnvironmentAsset, any Error>) {
        guard let install = curatedInstalls[key], install.id == id else { return }
        curatedInstalls[key] = nil
        // A Retry can arrive while the last cancelled download drains. Do
        // not start its replacement until the old commit/cleanup has ended.
        if install.worker.isCancelled, case .failure = result, !install.waiters.isEmpty {
            startCuratedInstall(preset, key: key, waiters: install.waiters)
        } else {
            for continuation in install.waiters.values { continuation.resume(with: result) }
        }
    }

    private func performCuratedInstall(_ preset: CuratedEnvironmentPreset) async throws -> EnvironmentAsset {
        try Task.checkCancellation()
        try await pruneUnavailableImportedAssets()

        if let existing = try await database.fetchEnvironmentAssets().first(where: {
            $0.sourceType == .imported
                && $0.name == preset.name
                && $0.sourceAttributionURL == preset.sourceAttributionURL
                && resolvedAssetURL(for: $0) != nil
        }) {
            return existing
        }

        return try await importEnvironment(
            fromRemote: preset.downloadURL,
            preferredName: preset.name,
            licenseName: preset.licenseName,
            sourceAttributionURL: preset.sourceAttributionURL,
            previewImagePath: nil,
            hdriYawOffset: preset.defaultHdriYawOffset,
            environmentTag: preset.defaultEnvironmentTag
        )
    }

    func importEnvironment(
        fromRemote sourceURL: URL,
        preferredName: String? = nil,
        licenseName: String? = nil,
        sourceAttributionURL: String? = nil,
        previewImagePath: String? = nil,
        hdriYawOffset: Float? = nil,
        environmentTag: String? = nil
    ) async throws -> EnvironmentAsset {
        guard let validatedSourceURL = EnvironmentURLPolicy.webURL(
            from: sourceURL.absoluteString,
            requiresHTTPS: true
        ) else {
            throw EnvironmentCatalogError.downloadFailed("Only HTTPS environment downloads are supported.")
        }
        try Self.validateRemoteSourceExtensionIfPresent(validatedSourceURL)
        try Self.rejectHostResolvingToPrivateAddress(validatedSourceURL)

        // Stage remote bytes directly to disk. The destination is deliberately
        // outside the managed catalog so Reset All Data cannot race a stale
        // download into recreating Application Support content.
        let rawTemporaryURL = fileManager.temporaryDirectory.appendingPathComponent(
            "remote-environment-\(UUID().uuidString).download",
            isDirectory: false
        )
        var typedTemporaryURL: URL?
        defer {
            if fileManager.fileExists(atPath: rawTemporaryURL.path) {
                try? fileManager.removeItem(at: rawTemporaryURL)
            }
            if let typedTemporaryURL,
               fileManager.fileExists(atPath: typedTemporaryURL.path) {
                try? fileManager.removeItem(at: typedTemporaryURL)
            }
        }

        let response: URLResponse
        do {
            response = try await remoteFileFetcher(validatedSourceURL, rawTemporaryURL)
        } catch let error as EnvironmentCatalogError {
            throw error
        } catch {
            throw EnvironmentCatalogError.downloadFailed(IndexerLogSanitizer.displayMessage(for: error))
        }

        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw EnvironmentCatalogError.downloadFailed("HTTP \(httpResponse.statusCode)")
        }

        let finalResponseURL = try Self.validatedRemoteResponseURL(
            response,
            fallbackURL: validatedSourceURL
        )
        try Self.rejectOversizeRemoteResponse(response)
        let resolvedExt = try Self.resolvedRemoteExtension(
            sourceURL: finalResponseURL,
            response: response
        )
        let sourceNameHint = Self.remoteSourceNameHint(
            originalURL: validatedSourceURL,
            finalURL: finalResponseURL
        )

        let sourceName = sourceNameHint
        let sanitizedSourceName = Self.sanitizedEnvironmentDisplayName(from: sourceName)
        let temporaryFileNameBase = sanitizedSourceName.map {
            "remote-\(UUID().uuidString)-\($0)"
        } ?? "remote-\(UUID().uuidString)"
        let temporaryFileName = "\(temporaryFileNameBase).\(resolvedExt)"
        let temporaryURL = fileManager.temporaryDirectory.appendingPathComponent(temporaryFileName)
        typedTemporaryURL = temporaryURL
        do {
            try fileManager.moveItem(at: rawTemporaryURL, to: temporaryURL)
        } catch {
            throw EnvironmentCatalogError.downloadFailed(IndexerLogSanitizer.displayMessage(for: error))
        }

        try Self.validateRemoteStagedFile(at: temporaryURL)
        try Task.checkCancellation()

        guard await assetValidator(temporaryURL) else {
            throw EnvironmentCatalogError.invalidAsset
        }

        return try await persistImportedAsset(
            sourceURL: temporaryURL,
            extension: resolvedExt,
            sourceNameHint: sourceNameHint,
            preferredName: preferredName,
            licenseName: licenseName,
            sourceAttributionURL: sourceAttributionURL,
            previewImagePath: previewImagePath,
            hdriYawOffset: hdriYawOffset,
            environmentTag: environmentTag
        )
    }

    private func persistImportedAsset(
        sourceURL: URL,
        extension ext: String,
        sourceNameHint: String? = nil,
        preferredName: String?,
        licenseName: String?,
        sourceAttributionURL: String?,
        previewImagePath: String?,
        hdriYawOffset: Float? = nil,
        environmentTag: String? = nil,
        beforeCommit: (@Sendable () async throws -> Void)? = nil
    ) async throws -> EnvironmentAsset {
        let id = UUID().uuidString
        let sourceName = sourceNameHint
            ?? sourceURL.deletingPathExtension().lastPathComponent
        let cleanedSourceName = Self.sanitizedEnvironmentDisplayName(from: sourceName)
        let cleanedPreferredName = Self.sanitizedEnvironmentDisplayName(from: preferredName)
        let cleanedFallbackName = Self.sanitizedEnvironmentDisplayName(
            from: sourceURL.deletingPathExtension().lastPathComponent
        )
        let resolvedName: String
        if let cleanedPreferredName {
            resolvedName = cleanedPreferredName
        } else if let cleanedSourceName {
            resolvedName = cleanedSourceName
        } else {
            resolvedName = cleanedFallbackName ?? Self.fallbackImportedEnvironmentName
        }
        let normalizedExt = EnvironmentImportValidationPolicy.normalizedExtension(for: ext)
        let targetFileName = normalizedExt.isEmpty ? id : "\(id).\(normalizedExt)"
        let targetURL = environmentsDirectory.appendingPathComponent(targetFileName, isDirectory: false)
        let thumbnailURL = environmentsDirectory.appendingPathComponent("\(id).thumb.png", isDirectory: false)

        // Validation and image analysis can be expensive, so keep them outside the
        // reset gate. The final managed-file + database commit below is intentionally
        // short and ordered against Reset All Data.
        let resolvedYawOffset: Float?
        if hdriYawOffset == nil, Self.hdriExtensions.contains(normalizedExt) {
            resolvedYawOffset = Self.resolveHdriYawOffset(
                from: await HDRIOrientationAnalyzer.detectScreenYaw(at: sourceURL)
            )
        } else {
            resolvedYawOffset = hdriYawOffset
        }

        // Preview thumbnails are only generated for model environments (.usdz /
        // .reality); HDRI/panorama assets already render a preview from their image
        // data, so those paths stay byte-identical (no generation, thumbnailPath nil).
        // Generation runs outside the mutation permit because QuickLook rendering is
        // expensive. A nil result is non-fatal: the model still imports with the
        // generic placeholder.
        let thumbnailData: Data?
        if EnvironmentImportValidationPolicy.modelExtensions.contains(normalizedExt) {
            thumbnailData = await modelThumbnailProvider.pngThumbnailData(
                for: sourceURL,
                maximumDimension: Self.importedModelThumbnailMaximumDimension
            )
        } else {
            thumbnailData = nil
        }
        try Task.checkCancellation()

        let asset = EnvironmentAsset(
            id: id,
            name: resolvedName,
            sourceType: .imported,
            assetPath: targetURL.path,
            thumbnailPath: thumbnailData != nil ? thumbnailURL.path : nil,
            licenseName: Self.sanitizedOptionalMetadataText(licenseName),
            sourceAttributionURL: Self.sanitizedSourceAttributionURL(sourceAttributionURL),
            previewImagePath: sanitizedPreviewImagePath(previewImagePath),
            hdriYawOffset: resolvedYawOffset,
            environmentTag: GenreEnvironmentSuggestionPolicy.normalizedEnvironmentTag(environmentTag),
            createdAt: Date(),
            isActive: false
        )

        let fileManagerBox = sendableFileManager
        try await withMutationPermit {
            try Task.checkCancellation()
            try fileManagerBox.value.createDirectory(
                at: self.environmentsDirectory,
                withIntermediateDirectories: true
            )

            var ownsTargetPath = false
            var wroteThumbnail = false
            do {
                // `id` is unique, but defensively reject a collision instead of
                // replacing an existing managed asset and making rollback lossy.
                guard !fileManagerBox.value.fileExists(atPath: targetURL.path) else {
                    throw CocoaError(.fileWriteFileExists)
                }
                ownsTargetPath = true
                try fileManagerBox.value.copyItem(at: sourceURL, to: targetURL)
                try Task.checkCancellation()

                // Persist the model thumbnail (if one was generated) before the DB
                // save so the row is never committed referencing a missing file.
                if let thumbnailData {
                    guard !fileManagerBox.value.fileExists(atPath: thumbnailURL.path) else {
                        throw CocoaError(.fileWriteFileExists)
                    }
                    try thumbnailData.write(to: thumbnailURL, options: .atomic)
                    wroteThumbnail = true
                }

                // A cancelled import can still finish its copy. Only the live
                // browser request may cross into the final catalog write.
                try Task.checkCancellation()
                if let beforeCommit { try await beforeCommit() }
                try Task.checkCancellation()
                try await self.database.saveEnvironmentAsset(asset)
            } catch {
                if wroteThumbnail && fileManagerBox.value.fileExists(atPath: thumbnailURL.path) {
                    try? fileManagerBox.value.removeItem(at: thumbnailURL)
                }
                if ownsTargetPath && fileManagerBox.value.fileExists(atPath: targetURL.path) {
                    try? fileManagerBox.value.removeItem(at: targetURL)
                }
                throw error
            }
        }
        notifyEnvironmentsChanged()
        return asset
    }

    private static func sanitizedEnvironmentDisplayName(from value: String?) -> String? {
        guard let rawValue = value else { return nil }
        let decodedValue = rawValue.removingPercentEncoding ?? rawValue
        let separators = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(CharacterSet(charactersIn: "/\\:"))
        let collapsedName = decodedValue
            .components(separatedBy: separators)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsedName.isEmpty else { return nil }

        let cappedName = String(collapsedName.prefix(maximumEnvironmentDisplayNameLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cappedName.isEmpty ? nil : cappedName
    }

    private static func sanitizedOptionalMetadataText(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func sanitizedSourceAttributionURL(_ value: String?) -> String? {
        EnvironmentURLPolicy.webURL(from: value, requiresHTTPS: true)?.absoluteString
    }

    private func sanitizedPreviewImagePath(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        if trimmed.hasPrefix("bundle://") {
            let relativePath = String(trimmed.dropFirst("bundle://".count))
            guard Self.urlInResourceBundle(relativePath: relativePath) != nil else {
                return nil
            }
            return "bundle://\(relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/")))"
        }

        guard let fileURL = EnvironmentURLPolicy.absoluteFileURL(fromStoredPath: trimmed),
              EnvironmentURLPolicy.fileURL(fileURL, isInside: environmentsDirectory),
              Self.isImportableRegularFile(fileURL) else {
            return nil
        }
        return fileURL.standardizedFileURL.path
    }

    @discardableResult
    func deleteAsset(id: String, importedOnly: Bool = false) async throws -> Bool {
        guard let existing = try await database.fetchEnvironmentAssets().first(where: { $0.id == id }),
              !importedOnly || existing.sourceType == .imported else {
            return false
        }

        let importedDeletionURLs = existing.sourceType == .imported
            ? managedImportedDeletionURLs(for: existing)
            : []
        let fileManagerBox = sendableFileManager

        let didDelete = try await withMutationPermit {
            try Task.checkCancellation()
            // Don't make a saved room look missing to concurrent catalog
            // readers until its row and selection update have committed.
            guard try await self.database.deleteEnvironmentAsset(id: id) else { return false }
            for fileURL in importedDeletionURLs where Self.isImportableRegularFile(fileURL) {
                try? fileManagerBox.value.removeItem(at: fileURL)
            }
            return true
        }

        if didDelete { notifyEnvironmentsChanged() }
        return didDelete
    }

    private func managedImportedDeletionURLs(for asset: EnvironmentAsset) -> [URL] {
        guard asset.sourceType == .imported else { return [] }

        var urls: [URL] = []
        var seenPaths: Set<String> = []
        func append(_ storedPath: String?) {
            guard let fileURL = managedImportedFileURL(fromStoredPath: storedPath) else { return }
            let path = fileURL.path
            guard seenPaths.insert(path).inserted else { return }
            urls.append(fileURL)
        }

        append(asset.assetPath)
        append(asset.previewImagePath)
        append(asset.thumbnailPath)
        return urls
    }

    func immersiveSpaceID(for asset: EnvironmentAsset) -> String {
        if asset.sourceType == .bundled, Self.builtInImmersiveSpaces.contains(asset.assetPath) {
            return asset.assetPath
        }

        let ext = URL(fileURLWithPath: asset.assetPath).pathExtension
        if EnvironmentImportValidationPolicy.routesToHDRISkybox(extension: ext) {
            return "hdriSkybox"
        }

        return "customEnvironment"
    }

    func resolvedAssetURL(for asset: EnvironmentAsset) -> URL? {
        assetAccess(for: asset).url
    }

    func assetAccess(for asset: EnvironmentAsset) -> EnvironmentAssetAccess {
        if asset.assetPath.hasPrefix("bundle://") {
            let relative = String(asset.assetPath.dropFirst("bundle://".count))
            guard let url = Self.urlInResourceBundle(relativePath: relative) else { return .missing }
            return .available(url)
        }

        guard let fileURL = managedImportedAssetURL(for: asset) else { return .missing }
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.shouldBlockEnvironmentRead(for: asset.id) { return .temporarilyUnavailable }
        #endif
        switch managedFileInspector(fileURL) {
        case .available: return .available(fileURL)
        case .confirmedUnavailable: return .missing
        case .inspectionUnavailable: return .temporarilyUnavailable
        }
    }

    @discardableResult
    private func pruneUnavailableImportedAssets(from knownAssets: [EnvironmentAsset]? = nil) async throws -> Bool {
        let assets: [EnvironmentAsset]
        if let knownAssets {
            assets = knownAssets
        } else {
            assets = try await database.fetchEnvironmentAssets()
        }
        var didPrune = false

        for asset in assets where shouldPruneUnavailableImportedAsset(asset) {
            try await deleteAsset(id: asset.id)
            didPrune = true
        }

        return didPrune
    }

    private func shouldPruneUnavailableImportedAsset(_ asset: EnvironmentAsset) -> Bool {
        guard asset.sourceType == .imported else { return false }
        guard !asset.assetPath.hasPrefix("bundle://") else { return false }
        return assetAccess(for: asset) == .missing
    }

    private func managedImportedAssetURL(for asset: EnvironmentAsset) -> URL? {
        guard asset.sourceType == .imported else { return nil }
        return managedImportedFileURL(fromStoredPath: asset.assetPath)
    }

    private func managedImportedFileURL(fromStoredPath storedPath: String?) -> URL? {
        guard let storedPath,
              let fileURL = EnvironmentURLPolicy.absoluteFileURL(fromStoredPath: storedPath),
              EnvironmentURLPolicy.fileURL(fileURL, isInside: environmentsDirectory) else {
            return nil
        }

        return fileURL.standardizedFileURL
    }

    private static func urlInResourceBundle(relativePath: String) -> URL? {
        EnvironmentURLPolicy.bundledResourceURL(relativePath: relativePath)
    }

    private static func validatedRemoteResponseURL(
        _ response: URLResponse,
        fallbackURL: URL
    ) throws -> URL {
        let finalURL = response.url ?? fallbackURL
        guard let validatedURL = EnvironmentURLPolicy.webURL(
            from: finalURL.absoluteString,
            requiresHTTPS: true
        ) else {
            throw EnvironmentCatalogError.downloadFailed("Only HTTPS environment downloads are supported.")
        }
        try validateRemoteSourceExtensionIfPresent(validatedURL)
        try rejectHostResolvingToPrivateAddress(validatedURL)
        return validatedURL
    }

    private static func remoteSourceNameHint(originalURL: URL, finalURL: URL) -> String? {
        for url in [finalURL, originalURL] {
            let candidate = url.deletingPathExtension().lastPathComponent
            if sanitizedEnvironmentDisplayName(from: candidate) != nil {
                return candidate
            }
        }
        return nil
    }

    nonisolated static func validatedRemoteRedirectRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url,
              let validatedURL = EnvironmentURLPolicy.webURL(
                from: url.absoluteString,
                requiresHTTPS: true
              ) else {
            return nil
        }

        do {
            try validateRemoteSourceExtensionIfPresent(validatedURL)
            try rejectHostResolvingToPrivateAddress(validatedURL)
            return request
        } catch {
            return nil
        }
    }

    /// Rejects a remote environment URL whose host resolves (via DNS/CNAME) to a
    /// private or reserved address, closing the gap where `EnvironmentURLPolicy`
    /// only blocks private *literal* hosts. Mirrors the indexer network policy so
    /// a public-looking hostname pointing at an internal service can't be fetched.
    nonisolated static func rejectHostResolvingToPrivateAddress(_ url: URL) throws {
        guard let host = url.host, !host.isEmpty else {
            throw EnvironmentCatalogError.downloadFailed("Invalid environment host.")
        }
        if PublicNetworkHostResolver.resolvesToPrivateOrReservedAddress(host: host) {
            throw EnvironmentCatalogError.downloadFailed("Environment host is not permitted.")
        }
    }

    private static func validateRemoteSourceExtensionIfPresent(_ sourceURL: URL) throws {
        let ext = sourceURL.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ext.isEmpty else { return }
        try validateExtension(ext)
    }

    private static func defaultAssetValidator(url: URL) async -> Bool {
        let ext = url.pathExtension.lowercased()
        let classification = EnvironmentImportValidationPolicy.classify(extension: ext)
        guard classification != .unsupported else { return false }

        guard FileManager.default.isReadableFile(atPath: url.path) else { return false }

        let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey])
        let fileSize = resourceValues?.fileSize ?? 0
        guard fileSize > 0 else { return false }
        guard EnvironmentImportValidationPolicy.isWithinSizeLimit(fileSize) else { return false }

        // HDRI / panorama files (HDR, EXR, PNG, JPG, JPEG) are validated via the image source.
        if case .hdri(let isHDR) = classification {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
            guard CGImageSourceGetCount(source) > 0 else { return false }
            guard imageSourceHasUsablePanoramaDimensions(source, isHDR: isHDR) else { return false }
            return imageSourceCreatesValidationThumbnail(source)
        }

        #if os(visionOS)
        do {
            let entity = try await Entity(contentsOf: url)
            return await CustomEnvironmentEntityTraversal.hierarchyIsWithinBudget(entity)
        } catch {
            return false
        }
        #else
        // A non-empty file with a supported extension is not proof that it is
        // a loadable RealityKit asset. Platforms without Entity validation
        // must fail closed instead of admitting corrupt USDZ/reality content.
        return false
        #endif
    }

    private static func imageSourceHasUsablePanoramaDimensions(
        _ source: CGImageSource,
        isHDR: Bool
    ) -> Bool {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return false
        }
        let width = pixelDimension(properties[kCGImagePropertyPixelWidth])
        let height = pixelDimension(properties[kCGImagePropertyPixelHeight])
        let resolvedWidth = width ?? 0
        let resolvedHeight = height ?? 0
        return EnvironmentImportValidationPolicy.hasUsablePanoramaDimensions(
            width: resolvedWidth,
            height: resolvedHeight
        ) && EnvironmentPanoramaResourcePolicy.permitsPanoramaSource(
            width: resolvedWidth,
            height: resolvedHeight,
            isHDR: isHDR
        )
    }

    private static func pixelDimension(_ value: Any?) -> Int? {
        if let value = value as? Int {
            return value
        }
        if let value = value as? NSNumber {
            return value.intValue
        }
        return nil
    }

    private static func imageSourceCreatesValidationThumbnail(_ source: CGImageSource) -> Bool {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldAllowFloat: false,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
    }

    static func resolveHdriYawOffset(from detectedYaw: Float?) -> Float {
        detectedYaw ?? 0
    }

    private static func validateExtension(_ ext: String) throws {
        guard EnvironmentImportValidationPolicy.isSupportedExtension(ext) else {
            throw EnvironmentCatalogError.unsupportedFileType
        }
    }

    private static func resolvedRemoteExtension(sourceURL: URL, response: URLResponse) throws -> String {
        let urlExt = normalizedSupportedExtension(sourceURL.pathExtension)
        let suggestedExt = normalizedSupportedExtension(response.suggestedFilename)
        let mimeExt = try normalizedRemoteMIMEExtension(
            response.mimeType,
            treatsUnsupportedAsAbsent: !hasExplicitContentType(response)
        )

        if let urlExt {
            try validateRemoteExtension(urlExt, isCompatibleWith: mimeExt)
            return urlExt
        }

        if let suggestedExt {
            try validateRemoteExtension(suggestedExt, isCompatibleWith: mimeExt)
            return suggestedExt
        }

        guard let mimeExt else {
            throw EnvironmentCatalogError.unsupportedFileType
        }
        return mimeExt
    }

    private static func normalizedSupportedExtension(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let ext = URL(fileURLWithPath: rawValue).pathExtension.isEmpty
            ? rawValue
            : URL(fileURLWithPath: rawValue).pathExtension
        let normalized = EnvironmentImportValidationPolicy.normalizedExtension(for: ext)
        return EnvironmentImportValidationPolicy.isSupportedExtension(normalized) ? normalized : nil
    }

    private static func normalizedRemoteMIMEExtension(
        _ rawMIMEType: String?,
        treatsUnsupportedAsAbsent: Bool
    ) throws -> String? {
        guard let rawMIMEType else { return nil }
        let mimeType = rawMIMEType
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let mimeType, !mimeType.isEmpty else { return nil }

        switch mimeType {
        case "application/octet-stream", "binary/octet-stream":
            return nil
        case "image/vnd.radiance", "image/x-hdr", "application/radiance":
            return "hdr"
        case "image/exr", "image/x-exr", "image/x-openexr", "application/x-exr":
            return "exr"
        case "image/png":
            return "png"
        case "image/jpeg", "image/jpg":
            return "jpg"
        case "model/vnd.usdz+zip", "application/vnd.usdz+zip", "model/usd", "application/x-usdz":
            return "usdz"
        case "model/vnd.reality", "application/vnd.apple.reality", "application/x-reality":
            return "reality"
        default:
            if treatsUnsupportedAsAbsent {
                return nil
            }
            throw EnvironmentCatalogError.unsupportedFileType
        }
    }

    private static func hasExplicitContentType(_ response: URLResponse) -> Bool {
        guard let httpResponse = response as? HTTPURLResponse else {
            return response.mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        guard let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type") else {
            return false
        }
        return !contentType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func validateRemoteExtension(_ ext: String, isCompatibleWith mimeExt: String?) throws {
        guard let mimeExt else { return }
        guard remoteExtensionsAreCompatible(ext, mimeExt) else {
            throw EnvironmentCatalogError.unsupportedFileType
        }
    }

    private static func remoteExtensionsAreCompatible(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        return Set([lhs, rhs]).isSubset(of: ["jpg", "jpeg"])
    }

    private static func rejectOversizeRemoteResponse(_ response: URLResponse) throws {
        guard response.expectedContentLength > Int64(EnvironmentImportValidationPolicy.maxFileSizeBytes) else {
            return
        }
        throw EnvironmentCatalogError.unsupportedFileType
    }

    private static func validateRemoteStagedFile(at url: URL) throws {
        guard isImportableRegularFile(url),
              let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let fileSize = resourceValues.fileSize else {
            throw EnvironmentCatalogError.downloadFailed("Downloaded file could not be read.")
        }
        guard fileSize > 0 else {
            throw EnvironmentCatalogError.downloadFailed("No data returned")
        }
        guard EnvironmentImportValidationPolicy.isWithinSizeLimit(fileSize) else {
            throw EnvironmentCatalogError.unsupportedFileType
        }
    }

    /// Rejects files that exceed the import size cap. Unknown sizes (e.g. unreadable
    /// attributes) are allowed through and validated downstream by the asset validator.
    private static func validateFileSize(at url: URL) throws {
        let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey])
        let fileSize = resourceValues?.fileSize ?? 0
        guard EnvironmentImportValidationPolicy.isWithinSizeLimit(fileSize) else {
            throw EnvironmentCatalogError.unsupportedFileType
        }
    }

    private static func isImportableRegularFile(_ url: URL) -> Bool {
        inspectManagedFileAvailability(url) == .available
    }

    private static func inspectManagedFileAvailability(_ url: URL) -> EnvironmentManagedFileAvailability {
        let resourceValues: URLResourceValues
        do {
            resourceValues = try url.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .isDirectoryKey,
            ])
        } catch {
            return isConfirmedMissingFileError(error)
                ? .confirmedUnavailable
                : .inspectionUnavailable
        }

        return resourceValues.isRegularFile == true
            && resourceValues.isSymbolicLink != true
            && resourceValues.isDirectory != true
            ? .available
            : .confirmedUnavailable
    }

    private static func isConfirmedMissingFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let missingCocoaCodes = [
            CocoaError.Code.fileNoSuchFile.rawValue,
            CocoaError.Code.fileReadNoSuchFile.rawValue,
        ]
        if nsError.domain == NSCocoaErrorDomain,
           missingCocoaCodes.contains(nsError.code) {
            return true
        }
        let missingPOSIXCodes = [
            Int(POSIXErrorCode.ENOENT.rawValue),
            Int(POSIXErrorCode.ENOTDIR.rawValue),
        ]
        if nsError.domain == NSPOSIXErrorDomain,
           missingPOSIXCodes.contains(nsError.code) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isConfirmedMissingFileError(underlying)
        }
        return false
    }

    private func withMutationPermit<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard let mutationGate, let mutationGeneration else {
            return try await operation()
        }
        return try await mutationGate.withPermit(
            generation: mutationGeneration,
            operation: operation
        )
    }

    nonisolated private func notifyEnvironmentsChanged() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .environmentsDidChange, object: nil)
        }
    }
}
