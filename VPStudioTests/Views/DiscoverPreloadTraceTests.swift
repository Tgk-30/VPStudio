import CoreGraphics
import Foundation
import os
import Testing
@testable import VPStudio

/// C10: the QA lines come from the banner's own plan and preparation (the
/// functions DiscoverFeaturedStage calls), with a recording loader.
@MainActor @Suite("Home banner preload QA lines")
struct DiscoverPreloadTraceTests {
    private typealias Plan = DiscoverFeaturedPreload
    private typealias Event = DiscoverPreloadTrace.Event
    private let items = [
        MediaPreview(id: "one", type: .movie, title: "Moonrise", backdropPath: "/moon.jpg"),
        MediaPreview(id: "two", type: .series, title: "The Green Line", backdropPath: "/river.jpg"),
        MediaPreview(id: "three", type: .movie, title: "Harbor", posterPath: "/harbor.jpg")
    ]

    /// The banner's inputs, read the way the stage reads them on each render.
    @MainActor private final class Banner {
        let workspace = DiscoverFeaturedWorkspace()
        let ids: [String]
        let owner: UUID
        let monitor = NetworkMonitor(monitorsSystemPath: false, qaPathHook: false)
        let cache = SecureArtworkMemoryCache()
        var smartPreloading = true
        let items: [MediaPreview]
        let log = OSAllocatedUnfairLock<[Event]>(initialState: [])
        var sink: DiscoverPreloadTrace.Sink { { [log] event in log.withLock { $0.append(event) } } }
        var events: [Event] { log.withLock { $0 } }

        init(items: [MediaPreview]) {
            self.items = items
            ids = items.map(\.id)
            owner = workspace.attach(lineup: ids)
        }

        func path(wifi: Bool = false, cellular: Bool = false, constrained: Bool = false) {
            monitor.observePath(isConnected: true, isExpensive: cellular, isConstrained: constrained)
        }

        var preload: Plan? {
            Plan.plan(rotation: workspace.rotationRequest(in: ids, owner: owner), items: items,
                      enabled: smartPreloading, networkAllows: monitor.allowsArtworkPreloading,
                      generation: cache.generation, trace: sink)
        }

        var withdrawalReason: DiscoverPreloadTrace.Reason {
            if !monitor.allowsArtworkPreloading { return .network }
            return smartPreloading ? .rotation : .preference
        }

        func prepare(_ plan: Plan, in pool: SecureArtworkRequestPool) async {
            await plan.prepare(in: pool, delay: .zero, trace: sink,
                               cancelReason: { self.withdrawalReason }) { self.preload }
        }
    }

    private actor Loader {
        var urls: [URL] = []
        var modes: [ArtworkLoadPurpose] = []
        var sawCancellation = false
        var holds = false
        init(holds: Bool = false) { self.holds = holds }
        func fetch(_ url: URL, _ mode: ArtworkLoadPurpose) async throws {
            urls.append(url)
            modes.append(mode)
            do {
                while holds { try await Task.sleep(for: .milliseconds(2)) }
            } catch {
                sawCancellation = error is CancellationError
                throw error
            }
        }
    }

    private func pool(_ banner: Banner, _ loader: Loader) throws -> SecureArtworkRequestPool {
        let context = try #require(CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        return SecureArtworkRequestPool(cache: banner.cache, loadForPurpose: { request, _, mode in
            try await loader.fetch(request.url, mode)
            return image
        })
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await condition()) {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(3))
        }
    }

    @Test func wifiRequestsTheNextBannersArtwork() async throws {
        let banner = Banner(items: items)
        banner.path(wifi: true)
        let loader = Loader()
        let plan = try #require(banner.preload)
        #expect(banner.events.isEmpty)
        await banner.prepare(plan, in: try pool(banner, loader))
        #expect(banner.events == [Event(banner: 1, kind: .backdrop, decision: .requested, reason: nil)])
        #expect(await loader.urls == [plan.request.url])
        #expect(await loader.modes == [.preload])
        #expect(banner.events.map(\.line) == ["VPSTUDIO_QA_PRELOAD banner=1 kind=backdrop decision=requested"])

        // The same artwork a second time is already in the cache: no request.
        await banner.prepare(plan, in: try pool(banner, loader))
        #expect(banner.events.last == Event(banner: 1, kind: .backdrop, decision: .skipped, reason: .alreadyCached))
        #expect(await loader.urls.count == 1)
    }

    @Test func cellularAndConstrainedPathsSkipWithoutARequest() async throws {
        for constrained in [false, true] {
            let banner = Banner(items: items)
            banner.path(cellular: !constrained, constrained: constrained)
            #expect(banner.preload == nil)
            #expect(banner.events == [Event(banner: 1, kind: .backdrop, decision: .skipped, reason: .network)])
            #expect(banner.events.first?.line
                    == "VPSTUDIO_QA_PRELOAD banner=1 kind=backdrop decision=skipped reason=network")
        }
    }

    @Test func cellularArrivingMidPreloadCancelsTheRequestAtTheLoader() async throws {
        let banner = Banner(items: items)
        banner.path(wifi: true)
        let loader = Loader(holds: true)
        let pool = try pool(banner, loader)
        let plan = try #require(banner.preload)
        // The stage's `.task(id: preload)` is the owner of this preparation.
        let running = Task { await banner.prepare(plan, in: pool) }
        try await waitFor { await loader.urls == [plan.request.url] }

        banner.path(cellular: true)
        #expect(banner.preload == nil, "The path change withdraws the plan")
        running.cancel() // what SwiftUI does when the task's id changes
        await running.value

        try await waitFor { await loader.sawCancellation }
        #expect(banner.events == [
            Event(banner: 1, kind: .backdrop, decision: .skipped, reason: .network),
            Event(banner: 1, kind: .backdrop, decision: .cancelled, reason: .network)
        ])
        #expect(banner.events.last?.line == "VPSTUDIO_QA_PRELOAD banner=1 kind=backdrop decision=cancelled reason=network")
        #expect(banner.cache.image(for: plan.request.url, maximumPixelSize: plan.request.maximumPixelSize) == nil)
    }

    @Test func turningSmartPreloadingOffSkipsForThePreference() async throws {
        let banner = Banner(items: items)
        banner.path(wifi: true)
        banner.smartPreloading = false
        #expect(banner.preload == nil)
        #expect(banner.events == [Event(banner: 1, kind: .backdrop, decision: .skipped, reason: .preference)])
        // Preference is reported ahead of the path.
        banner.path(cellular: true)
        _ = banner.preload
        #expect(banner.events.last?.reason == .preference)
    }

    @Test func noFreeWorkerAfterFourTriesSkipsForTheBudget() async throws {
        let banner = Banner(items: items)
        banner.path(wifi: true)
        let loader = Loader(holds: true)
        let pool = try pool(banner, loader)
        let plan = try #require(banner.preload)
        // Visible demand holds a worker, so an idle slot never appears.
        let visible = Task { try await pool.image(for: plan.request, generation: banner.cache.generation) }
        try await waitFor { await loader.urls.count == 1 }
        await banner.prepare(plan, in: pool)
        #expect(banner.events == [Event(banner: 1, kind: .backdrop, decision: .skipped, reason: .budget)])
        visible.cancel()
        _ = try? await visible.value
    }

    @Test func linesWriteOncePerDecisionAndNothingWithoutTheVariable() {
        // The test process has no VPSTUDIO_QA_NETWORK_PATH_HOOK: no sink at all.
        #expect(DiscoverPreloadTrace.live == nil)
        let written = OSAllocatedUnfairLock<[String]>(initialState: [])
        let sink = DiscoverPreloadTrace.lines { line in written.withLock { $0.append(line) } }
        let skip = Event(banner: 2, kind: .backdrop, decision: .skipped, reason: .network)
        for _ in 0..<5 { sink(skip) } // one per render
        sink(Event(banner: 2, kind: .logo, decision: .requested, reason: nil))
        sink(Event(banner: 2, kind: .backdrop, decision: .requested, reason: nil))
        sink(skip)
        let lines = written.withLock { $0 }
        #expect(lines == [
            "VPSTUDIO_QA_PRELOAD banner=2 kind=backdrop decision=skipped reason=network",
            "VPSTUDIO_QA_PRELOAD banner=2 kind=logo decision=requested",
            "VPSTUDIO_QA_PRELOAD banner=2 kind=backdrop decision=requested",
            "VPSTUDIO_QA_PRELOAD banner=2 kind=backdrop decision=skipped reason=network"
        ])
        for line in lines {
            #expect(!line.contains("http") && !line.contains("?") && !line.contains("Green") && !line.contains("/"))
        }
    }
}
