import ImageIO
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Inline Library viewing stats", .serialized)
@MainActor
struct LibraryHistoryInsightsTests {
    @Test func theDevicePreferenceIsOffByDefaultAndOnlyReadsInUnfilteredHistory() throws {
        let suite = "com.tgk30.VPStudio.QA.HistoryInsights.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = LibraryViewingStatsPreference.storageKey
        let defaultValue = LibraryViewingStatsPreference.defaultValue
        let settings = AppStorage(wrappedValue: defaultValue, key, store: defaults)
        let history = AppStorage(wrappedValue: defaultValue, key, store: defaults)
        #expect(!settings.wrappedValue && !history.wrappedValue)
        settings.wrappedValue = true
        #expect(history.wrappedValue)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(reopened.bool(forKey: key))
        for enabled in [false, true] {
            for isHistory in [false, true] {
                for isFiltering in [false, true] {
                    for canRead in [false, true] {
                        #expect(LibraryViewingStatsPreference.shouldLoad(enabled: enabled, isHistory: isHistory,
                            isFiltering: isFiltering, canRead: canRead) == (enabled && isHistory && !isFiltering && canRead))
                    }
                }
            }
        }
        settings.wrappedValue = defaultValue
        #expect(!history.wrappedValue)
    }

    @Test func latestReadWinsAndAHiddenSummaryCannotBeRepublished() async throws {
        let (database, now) = try await fixture()
        let first = try await database.fetchLibraryViewingStats(now: now)
        let loader = LibraryHistoryInsightsLoader()
        await loader.read { first }
        #expect(loader.phase == .ready(first))

        let gate = ReadGate()
        defer { Task { await gate.release() } }
        let older = Task {
            await loader.read {
                await gate.wait()
                return first
            }
        }
        try await waitUntil { await gate.isWaiting }
        #expect(loader.phase == .reading(first))

        try await database.saveWatchHistory(.init(id: "newer", mediaId: "newer", title: "Newer",
            progress: 300, duration: 500, watchedAt: now.addingTimeInterval(-5), isCompleted: true))
        let next = try await database.fetchLibraryViewingStats(now: now)
        #expect(next.entryCount == first.entryCount + 1)
        await loader.read { try await database.fetchLibraryViewingStats(now: now) }
        await gate.release()
        await older.value
        #expect(loader.phase == .ready(next))

        let hiding = ReadGate()
        defer { Task { await hiding.release() } }
        let pending = Task {
            await loader.read {
                await hiding.wait()
                return first
            }
        }
        try await waitUntil { await hiding.isWaiting }
        loader.invalidate()
        await hiding.release()
        await pending.value
        #expect(loader.phase == .idle && loader.phase.lastRead == nil)
    }

    @Test func failureIsLocalAndRetryDoesNotChangeSavedHistory() async throws {
        let (database, now) = try await fixture()
        let before = try await database.fetchWatchHistory()
        let expected = try await database.fetchLibraryViewingStats(now: now)
        let loader = LibraryHistoryInsightsLoader()
        await loader.read { throw CocoaError(.fileReadUnknown) }
        #expect(loader.phase == .unavailable(nil))
        await loader.read { try await database.fetchLibraryViewingStats(now: now) }
        #expect(loader.phase == .ready(expected) && expected.completedCount == 1)
        await loader.read { throw CocoaError(.fileReadUnknown) }
        #expect(loader.phase == .unavailable(expected))
        await loader.read { try await database.fetchLibraryViewingStats(now: now) }
        #expect(loader.phase == .ready(expected))
        #expect(try await database.fetchWatchHistory() == before)
    }

    @Test func rendersTheProductionSummaryAtStandardAndLargestText() async throws {
        let (database, now) = try await fixture()
        let stats = try await database.fetchLibraryViewingStats(now: now)
        #expect(stats.entryCount == 3 && stats.completedCount == 1 && stats.estimatedSeconds == 8_800)
        #expect(stats.topGenres.first?.name == "Science Fiction and Fantasy")
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_HISTORY_INSIGHTS_OUTPUT"]
        try render(.ready(stats), width: 792, size: .large, root: root, name: "01-history-stats")
        try render(.ready(stats), width: 454, size: .accessibility5, root: root, name: "02-history-stats-largest")
        try render(.unavailable(stats), width: 454, size: .accessibility5, root: root, name: "03-history-stats-retry")
    }

    private func render(_ phase: LibraryHistoryInsightsLoader.Phase, width: CGFloat, size: DynamicTypeSize,
                        root: String?, name: String) throws {
        let view = LibraryHistoryInsights(phase: phase, onDetails: {}, onRetry: {})
            .padding(VPSpace.normal)
            .frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int(width) && image.height > 100)
        print("HISTORY_INSIGHTS_RENDER \(name) dimensions=\(image.width)x\(image.height)")
        if let root {
            let url = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name + ".png")
            let png = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(png, image, nil)
            try #require(CGImageDestinationFinalize(png))
        }
    }

    private func fixture() async throws -> (DatabaseManager, Date) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let now = Date(timeIntervalSince1970: 1_795_726_800)
        let movie = MediaItem(id: "movie-omdb-tt1234567", type: .movie, title: "Observatory",
                              genres: ["Science Fiction and Fantasy"])
        try await database.saveMediaItem(movie)
        try await database.saveWatchHistory(.init(id: "movie", mediaId: movie.id, title: movie.title,
            progress: 6_940, duration: 7_200, watchedAt: now.addingTimeInterval(-60), isCompleted: true))
        try await database.saveWatchHistory(.init(id: "second", mediaId: "series-a", episodeId: "s02e04",
            title: "The Long Way Home", progress: 1_100, duration: 2_400, watchedAt: now.addingTimeInterval(-86_460), isCompleted: false))
        try await database.saveWatchHistory(.init(id: "third", mediaId: "series-a", episodeId: "s02e03",
            title: "The Long Way Home", progress: 500, duration: 2_400, watchedAt: now.addingTimeInterval(-172_860), isCompleted: false))
        try await database.saveTasteEvent(.init(mediaId: movie.id, eventType: .rated, feedbackScale: .oneToHundred,
            feedbackValue: 94, createdAt: now.addingTimeInterval(-30)))
        return (database, now)
    }

    private func waitUntil(_ ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await ready()), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try await #require(await ready())
    }
}

private actor ReadGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var isWaiting: Bool { !waiters.isEmpty }

    func wait() async {
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
    }

    func release() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
