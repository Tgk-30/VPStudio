import Foundation
import Testing
@testable import VPStudio

/// Never point a reset at the test host's defaults, files, Keychain or caches.
@MainActor
final class ResetSandbox {
    let domain = "reset-test.\(UUID())"
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let memory = SecureArtworkMemoryCache()
    let dependencies: AppState.ResetDependencies

    init() throws {
        let defaults = try #require(UserDefaults(suiteName: domain))
        let support = root.appendingPathComponent("Support", isDirectory: true)
        let caches = root.appendingPathComponent("Caches", isDirectory: true)
        let disk = SecurePublicArtworkDiskCache(directory: caches.appendingPathComponent("VPStudio/PublicArtwork-v1"),
                                                memory: memory)
        let pool = SecureArtworkRequestPool(cache: memory, load: { _ in throw URLError(.notConnectedToInternet) })
        var isolated = AppState.ResetDependencies(defaults: defaults, domain: domain, notifications: NotificationCenter(),
            network: NetworkModeState(), responses: URLCache(memoryCapacity: 256_000, diskCapacity: 0), artwork: pool,
            savedArtwork: .makeSavedPublicArtworkPool(cache: memory, disk: disk), disk: disk,
            supportRoot: support, cacheRoot: caches, namespaceStore: TestSecretStore())
        #if os(visionOS)
        isolated.panoramas = HDRIDecodedImageCache()
        #endif
        dependencies = isolated
    }

    func close() {
        dependencies.defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: root)
    }
}
