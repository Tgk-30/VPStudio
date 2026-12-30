import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Visible service setup and Settings visits")
struct SettingsServiceReviewTests {
    @Test func reviewOffersOnlyReachableDestinationsAndRetainsFullMode() {
        var snapshot = SettingsStatusSnapshot()
        snapshot.aiProvider = .anthropic
        snapshot.hasOpenAIKey = true
        let full = SettingsServiceReview.statuses(snapshot, experience: .advanced)
        let simple = SettingsServiceReview(statuses: full, experience: .simple)
        let advanced = SettingsServiceReview(statuses: full, experience: .advanced)
        #expect(simple.total == 3)
        #expect(advanced.total == 5)
        #expect(Set(simple.warnings) == [.metadata, .debrid])
        #expect(Set(advanced.warnings) == [.indexers, .metadata, .debrid, .ai])
        #expect(simple.warnings == advanced.warnings.filter(BrowsingExperience.simple.allows))
        #expect(simple.warnings.count == RootNavigationBadgePolicy.settingsWarningCount(from: snapshot, experience: .simple))
        #expect(advanced.warnings.count == RootNavigationBadgePolicy.settingsWarningCount(from: snapshot))
        snapshot.activeDebridCount = 1
        snapshot.hasMetadataKey = true
        let ready = SettingsServiceReview(snapshot: snapshot, experience: .simple)
        #expect(ready.warnings.isEmpty)
        #expect(ready.progressLabel == "2/3 essentials configured")
        #expect(RootNavigationBadgePolicy.settingsWarningCount(from: snapshot, experience: .simple) == 0)
        #expect(RootNavigationBadgePolicy.settingsWarningCount(from: snapshot, experience: .advanced) == 2)
    }

    @Test func allStatusCombinationsAgreeWithTheVisibleServiceList() {
        let essentials = SettingsNavigationCatalog.essentialDestinations
        let kinds: [SettingsStatusKind] = [.neutral, .warning, .positive]
        for index in 0..<243 {
            var code = index
            var statuses: [SettingsDestination: SettingsDestinationStatus] = [:]
            for item in essentials {
                statuses[item] = .init(message: "", kind: kinds[code % 3])
                code /= 3
            }
            for mode in BrowsingExperience.allCases {
                let rows = mode.groups(matching: "", pinsAppearance: true, recent: nil).flatMap(\.destinations)
                let review = SettingsServiceReview(statuses: statuses, experience: mode)
                #expect(Set(review.warnings) == Set(rows.filter { statuses[$0]?.kind == .warning }))
                #expect(review.configured == rows.filter { statuses[$0]?.kind == .positive }.count)
                #expect(review.total == rows.filter(\.isEssential).count)
            }
        }
    }

    @Test func readingSettingsLeavesMissingImportsAndTheSelectionAlone() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let unavailable = EnvironmentAsset(id: "absent", name: "Dusk", sourceType: .imported,
            assetPath: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png").path,
            isActive: true)
        try await db.saveEnvironmentAsset(unavailable)
        let before = try await db.fetchEnvironmentAssets()
        let vault = ReviewSecrets()
        let settings = SettingsManager(database: db, secretStore: vault)
        let state = AppState(database: db, secretStore: vault, settingsManager: settings)
        let badge = try await SettingsStatusReader.read(in: state, experience: .simple, includingDetails: false)
        #expect(badge.environmentAssetCount == 0)
        for mode in BrowsingExperience.allCases {
            let result = try await SettingsStatusReader.read(in: state, experience: mode, includingDetails: true)
            #expect(result.environmentAssetCount == before.count)
            #expect(try await db.fetchEnvironmentAssets() == before)
            #expect(try await db.fetchActiveEnvironmentAsset()?.id == unavailable.id)
        }
    }

    @Test func unavailableHiddenProviderCannotBlockSimpleOrOverwriteActiveMode() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let vault = ReviewSecrets()
        let settings = SettingsManager(database: db, secretStore: vault)
        let state = AppState(database: db, secretStore: vault, settingsManager: settings)
        let client = state.yawfStreamClient
        try await settings.setString(key: SettingsKeys.openAIApiKey, value: "fixture")
        try await settings.setString(key: BrowsingExperienceStore.storageKey, value: "simple")
        await state.browsingExperience.load(settings, client: client)
        await vault.rejectAI(true)
        let count = try await RootNavigationBadgePolicy.readSettingsWarningCount(in: state)
        let simple = try await SettingsStatusReader.read(in: state, experience: .simple, includingDetails: true)
        #expect(count == SettingsServiceReview(snapshot: simple, experience: .simple).warnings.count)
        #expect(await vault.reads == 0)
        await state.browsingExperience.select(.advanced, from: .local(.simple), settings: settings, client: client)
        await #expect(throws: CocoaError.self) {
            try await RootNavigationBadgePolicy.readSettingsWarningCount(in: state)
        }
        #expect(await vault.reads == 1)
        await vault.rejectAI(false)
        let recovered = try await SettingsStatusReader.read(in: state, experience: .advanced, includingDetails: true)
        #expect(recovered.hasOpenAIKey)
        #expect(try await RootNavigationBadgePolicy.readSettingsWarningCount(in: state)
            == SettingsServiceReview(snapshot: recovered, experience: .advanced).warnings.count)
    }

    @Test func lateAdvancedResultCannotReachASimpleBadge() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let vault = ReviewSecrets()
        let settings = SettingsManager(database: db, secretStore: vault)
        let state = AppState(database: db, secretStore: vault, settingsManager: settings)
        let client = state.yawfStreamClient
        try await settings.setString(key: SettingsKeys.openAIApiKey, value: "fixture")
        await state.browsingExperience.load(settings, client: client)
        await vault.hold()
        let read = Task { try await RootNavigationBadgePolicy.readSettingsWarningCount(in: state) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await vault.waiting), ContinuousClock.now < deadline { await Task.yield() }
        #expect(await vault.waiting)
        await state.browsingExperience.select(.simple, from: .local(.advanced), settings: settings, client: client)
        await vault.release()
        #expect(state.browsingExperience.source.mode == .simple)
        await #expect(throws: CancellationError.self) { try await read.value }
        let current = try await RootNavigationBadgePolicy.readSettingsWarningCount(in: state)
        #expect(current == 2)
    }

    #if os(visionOS)
    // The old fitted horizontal/vertical stack reported a plausible height
    // even when the two-line first link painted over the second one.
    @Test func fourLargeLinksOccupyFourDistinctBandsAtNarrowWidths() throws {
        let missing = SettingsServiceReview(snapshot: SettingsStatusSnapshot(), experience: .advanced)
        try #require(missing.warnings.count == 4)
        for width in [288, 384] {
            let links = SettingsReviewLinks(warnings: missing.warnings)
                .frame(width: CGFloat(width), alignment: .leading)
                .environment(\.dynamicTypeSize, .accessibility5).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: links).cgImage)
            let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
            let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            var bands: [Range<Int>] = []
            var start: Int?
            for y in 0...image.height {
                let occupied = y < image.height && (0..<width).contains {
                    data[y * context.bytesPerRow + $0 * 4 + 3] > 0
                }
                if occupied {
                    start = start ?? y
                } else if let top = start {
                    bands.append(top..<y)
                    start = nil
                }
            }
            try #require(bands.count == 4)
            #expect(bands.allSatisfy { $0.count >= 60 })
            for index in 1..<4 {
                #expect(bands[index].lowerBound - bands[index - 1].upperBound >= 6)
            }
        }
    }

    @Test func serviceSetupAndRetryAtBothTextSizes() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_SERVICES_RENDER"] else { return }
        let folder = URL(fileURLWithPath: path)
        let missing = SettingsServiceReview(snapshot: SettingsStatusSnapshot(), experience: .advanced)
        let complete = SettingsServiceReview(snapshot: .init(activeDebridCount: 1, hasMetadataKey: true), experience: .simple)
        for (key, width, size) in [("regular", CGFloat(820), DynamicTypeSize.large),
                                   ("narrow", CGFloat(416), .accessibility5)] {
            for (state, review) in [("advanced", Optional(missing)), ("ready", complete), ("loading", nil), ("failed", nil)] {
                let card = SettingsServiceSetupCard(review: review, failed: state == "failed", onSetup: {}, onRetry: {})
                    .frame(width: width, alignment: .leading).padding(16)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    .background(Color(red: 0.07, green: 0.09, blue: 0.14))
                let image = try #require(ImageRenderer(content: card).uiImage)
                #expect(image.size.width == width + 32)
                #expect(image.size.height >= 80)
                try #require(image.pngData()).write(to: folder.appendingPathComponent("\(key)-\(state).png"))
            }
        }
    }
    #endif
}

private actor ReviewSecrets: SecretStore {
    private var values: [String: String] = [:]
    private var rejectsAI = false
    private var shouldHold = false
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var reads = 0
    var waiting: Bool { gate != nil }

    func rejectAI(_ value: Bool) { rejectsAI = value; reads = 0 }
    func hold() { shouldHold = true }
    func release() {
        shouldHold = false
        gate?.resume()
        gate = nil
    }
    func setSecret(_ value: String, for key: String) async throws { values[key] = value }
    func getSecret(for key: String) async throws -> String? {
        if key == SecretKey.setting(SettingsKeys.openAIApiKey) {
            reads += 1
            if rejectsAI { throw CocoaError(.fileReadNoPermission) }
            if shouldHold { await withCheckedContinuation { gate = $0 } }
        }
        return values[key]
    }
    func deleteSecret(for key: String) async throws { values.removeValue(forKey: key) }
    func deleteAllSecrets() async throws { values.removeAll() }
}
