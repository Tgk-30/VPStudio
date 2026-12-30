import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor @Suite("Home banner preloading")
struct FeaturedArtworkPreloadTests {
    private typealias Plan = DiscoverFeaturedPreload
    private typealias Pool = SecureArtworkRequestPool
    private let items = [
        MediaPreview(id: "one", type: .movie, title: "Moonrise", backdropPath: "/moon.jpg"),
        MediaPreview(id: "two", type: .series, title: "The Green Line", posterPath: "/line.jpg", backdropPath: "/river.jpg"),
        MediaPreview(id: "three", type: .movie, title: "Harbor", posterPath: "/harbor.jpg")
    ]

    private func plan(_ items: [MediaPreview], index: Int = 0, enabled: Bool = true, networkAllows: Bool = true,
                      generation: Int = 0) -> Plan? {
        let workspace = DiscoverFeaturedWorkspace()
        let ids = items.map(\.id)
        let owner = workspace.attach(lineup: ids)
        if index != 0 { workspace.select(ids[index], in: ids, owner: owner) }
        return Plan(rotation: workspace.rotationRequest(in: ids, owner: owner), items: items,
                    enabled: enabled, networkAllows: networkAllows, generation: generation)
    }

    @Test func nextOnlyMatchesVisibleSizeAndWrapsToTheFirstTitle() throws {
        let next = try #require(plan(items))
        #expect(next.request.url.absoluteString == "https://image.tmdb.org/t/p/w1280/river.jpg")
        #expect(next.request.maximumPixelSize == 1_536)
        let poster = try #require(plan(items, index: 1))
        #expect(poster.request.url.absoluteString == "https://image.tmdb.org/t/p/w500/harbor.jpg")
        #expect(poster.request.maximumPixelSize == 512)
        #expect(plan(items, index: 2)?.request == DiscoverFeaturedArtwork.primary(items[0]))
        #expect(plan([]) == nil)
        #expect(plan([items[1]]) == nil)
        #expect(plan(items, enabled: false) == nil)
        #expect(plan(items, networkAllows: false) == nil)
    }

    @Test func neverSkipsAheadBorrowsAnotherTitleOrPreloadsSignedPaths() throws {
        let original = try #require(plan(items))
        var changed = items
        changed.swapAt(1, 2)
        #expect(Plan(rotation: original.rotation, items: changed, enabled: true, networkAllows: true, generation: 0) == nil)
        changed = items
        changed[1].posterPath = nil
        for path in [nil, "/moon.jpg", "https://image.tmdb.org/t/p/w1280/river.jpg?x=1", "file:///a.jpg",
                     "https://other.example/cover.jpg", "https://image.tmdb.org/t/p/w1280/bad/path.jpg"] {
            changed[1].backdropPath = path
            #expect(plan(changed) == nil)
        }
        changed[1].backdropPath = "/new.jpg"
        let updated = Plan(rotation: original.rotation, items: changed, enabled: true, networkAllows: true, generation: 0)
        #expect(updated != nil && updated != original)
    }

    @Test func networkPermissionRequiresAFreshUnmeteredUnconstrainedPath() throws {
        let monitor = NetworkMonitor(monitorsSystemPath: false)
        #expect(!monitor.allowsArtworkPreloading)
        for flags in [(true, false, false), (true, false, true), (true, true, false),
                      (true, true, true), (false, false, false), (true, false, false)] {
            monitor.observePath(isConnected: flags.0, isExpensive: flags.1, isConstrained: flags.2)
            #expect(monitor.allowsArtworkPreloading == (flags.0 && !flags.1 && !flags.2))
        }
        let url = try #require(plan(items)?.request.url)
        let background = ArtworkLoadPurpose.preload.request(for: url)
        let visible = ArtworkLoadPurpose.display.request(for: url)
        #expect(background.url == url && !background.allowsExpensiveNetworkAccess && !background.allowsConstrainedNetworkAccess)
        #expect(visible == URLRequest(url: url))
        #expect(visible.allowsExpensiveNetworkAccess && visible.allowsConstrainedNetworkAccess)
    }

    @Test func manualChoiceRecoveryLineupAndRemountRevokePendingPreparation() async throws {
        let workspace = DiscoverFeaturedWorkspace()
        let ids = items.map(\.id)
        let token = workspace.attach(lineup: ids)
        func current() -> Plan? {
            Plan(rotation: workspace.rotationRequest(in: ids, owner: token), items: items, enabled: true,
                 networkAllows: true, generation: 0)
        }
        let pool = Pool(cache: .init()) { _ in
            Issue.record("Revoked Home work reached the loader")
            throw CancellationError()
        }
        let before = try #require(current())
        workspace.setLineupPresented(true, owner: token)
        #expect(current() == nil)
        workspace.setLineupPresented(false, owner: token)
        #expect(current() != before)
        await before.prepare(in: pool, delay: .zero, current: current)
        workspace.select(ids[1], in: ids, owner: token, holdRotation: true)
        #expect(current() == nil)
        workspace.releaseSelectionHold(owner: token)
        let after = try #require(current())
        workspace.setRecoveryPresented(true, owner: token)
        #expect(current() == nil)
        await after.prepare(in: pool, delay: .zero, current: current)
        workspace.setRecoveryPresented(false, owner: token)
        let last = try #require(current())
        _ = workspace.attach(lineup: ids)
        #expect(current() == nil)
        await last.prepare(in: pool, delay: .zero, current: current)
    }

    @Test func offAndOnPersistLocallyAndAreNotPartOfAnAppearancePreset() throws {
        let key = "VPStudio.WarmBanner.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        func setting() -> AppStorage<Bool> {
            AppStorage(wrappedValue: Plan.defaultValue, Plan.storageKey, store: defaults)
        }
        let backing = setting()
        let toggle = AppearanceSmartPreloading(enabled: Binding(get: { backing.wrappedValue }, set: { backing.wrappedValue = $0 }))
        #expect(toggle.enabled)
        toggle.enabled = false
        let looks = VPAppearanceStore(defaults: defaults)
        looks.update { $0.motion = .reduced }
        looks.restoreDefaults()
        #expect(!setting().wrappedValue)
        #expect(defaults.object(forKey: Plan.storageKey) as? Bool == false)
        toggle.enabled = true
        #expect(setting().wrappedValue)
        for query in ["Smart Preloading", "preload banners", "Low Data Mode", "metered connections"] {
            let commands = QuickJump.results(query, preferences: .init(), canSaveTheme: false)
            #expect(commands.contains(.setting(.appearance)))
        }
    }

    private actor Origin {
        var calls: [ArtworkLoadPurpose] = []
        var released = false
        func fetch(_ mode: ArtworkLoadPurpose) async throws {
            calls.append(mode)
            while !released { try await Task.sleep(for: .milliseconds(2)) }
        }
        func release() { released = true }
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await condition()) {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(3))
        }
    }

    private func bitmap(poster: Bool = false) throws -> CGImage {
        let width = poster ? 120 : 320, height = 180
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.08, green: 0.92, blue: 0.4, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    @Test func theNextTitlesLogoIsWarmedAfterItsArtwork() async throws {
        let workspace = DiscoverFeaturedWorkspace()
        let ids = items.map(\.id)
        let owner = workspace.attach(lineup: ids)
        let logoURL = try #require(URL(string: "https://image.tmdb.org/t/p/original/two-logo.png"))
        let cache = SecureArtworkMemoryCache()
        let plan = try #require(Plan(rotation: workspace.rotationRequest(in: ids, owner: owner), items: items,
            enabled: true, networkAllows: true, generation: cache.generation) { $0.id == "two" ? logoURL : nil })
        #expect(plan.logo == .init(url: logoURL, maximumPixelSize: DiscoverFeaturedStageLayout.logoPixelSize))
        #expect(plan != self.plan(items), "A logo arriving later restarts the preparation")
        // Only public TMDB paths are warmed.
        let unsigned = Plan(rotation: plan.rotation, items: items, enabled: true, networkAllows: true,
                            generation: 0) { _ in URL(string: "https://other.example/logo.png") }
        #expect(unsigned?.logo == nil)

        let fetched = FetchLog()
        let image = try bitmap()
        let pool = Pool(cache: cache, maximumConcurrentRequests: 2, load: { request in
            await fetched.record(request.url)
            return image
        })
        await plan.prepare(in: pool, delay: .zero) { plan }
        #expect(await fetched.urls == [plan.request.url, logoURL])
        #expect(cache.image(for: logoURL, maximumPixelSize: DiscoverFeaturedStageLayout.logoPixelSize) != nil)
    }

    private actor FetchLog {
        var urls: [URL] = []
        func record(_ url: URL) { urls.append(url) }
    }

    @Test func onlyIdleWorkersPreloadAndVisibleDemandCanTakeOver() async throws {
        let cache = SecureArtworkMemoryCache()
        let gen = cache.generation
        let first = try #require(plan(items, generation: gen))
        let second = try #require(plan(items, index: 1)?.request)
        let origin = Origin()
        defer { Task { await origin.release() } }
        let image = try bitmap()
        let pool = Pool(cache: cache, maximumConcurrentRequests: 2, loadForPurpose: { _, _, mode in
            try await origin.fetch(mode)
            return image
        })
        let warming = Task { await first.prepare(in: pool, delay: .zero) { first } }
        try await waitFor { await origin.calls == [.preload] }
        #expect(await pool.preloadIfIdle(second, generation: gen) == .busy)
        #expect(await pool.waiterCount(for: second) == 0)
        let joined = Task { try await pool.image(for: first.request, generation: gen) }
        let visible = Task { try await pool.image(for: second, generation: gen) }
        try await waitFor { await pool.waiterCount(for: first.request) == 2 }
        try await waitFor { await origin.calls == [.preload, .display] }
        warming.cancel()
        await warming.value
        #expect(await pool.waiterCount(for: first.request) == 1)
        await origin.release()
        #expect(try await joined.value.width == image.width)
        #expect(try await visible.value.width == image.width)
        #expect(await pool.preloadIfIdle(first.request, generation: gen) == .ready)
        #expect(await origin.calls == [.preload, .display])
    }

    @Test func visibleSizesSharingARefusedPreloadRetryAsOrdinaryDemand() async throws {
        let cache = SecureArtworkMemoryCache()
        let gen = cache.generation
        let request = try #require(plan(items)?.request)
        let small = Pool.Request(url: request.url, maximumPixelSize: 512)
        let origin = Origin()
        defer { Task { await origin.release() } }
        let bodies = SecureArtworkBodyPool(cache: cache, loadForPurpose: { _, mode in
            try await origin.fetch(mode)
            if mode == .preload { throw Pool.PreloadError.transportUnavailable }
            return Data([1])
        })
        let image = try bitmap()
        let pool = Pool(cache: cache, loadForPurpose: { request, gen, mode in
            _ = try await bodies.data(for: request.url, generation: gen, purpose: mode)
            return image
        })
        let warming = Task { await pool.preloadIfIdle(request, generation: gen) }
        try await waitFor { await origin.calls == [.preload] }
        let exact = Task { try await pool.image(for: request, generation: gen) }
        let thumbnail = Task { try await pool.image(for: small, generation: gen) }
        try await waitFor { await pool.waiterCount(for: request) == 2 }
        try await waitFor { await bodies.waiterCount(for: request.url, generation: gen) == 2 }
        await origin.release()
        #expect(await warming.value == .skipped)
        #expect(try await exact.value.width == image.width)
        #expect(try await thumbnail.value.width == image.width)
        #expect(await origin.calls.filter { $0 == .preload }.count == 1)
        #expect(await origin.calls.last == .display)
    }

    @Test func cancelledOrObsoletePreloadsLeaveNoPixelsAndNoNegativeEntry() async throws {
        let cache = SecureArtworkMemoryCache()
        let request = try #require(plan(items)?.request)
        let gen = cache.generation
        let origin = Origin()
        defer { Task { await origin.release() } }
        let image = try bitmap()
        let pool = Pool(cache: cache, loadForPurpose: { _, _, mode in
            try await origin.fetch(mode)
            return image
        })
        let task = Task { await pool.preloadIfIdle(request, generation: gen) }
        try await waitFor { await origin.calls == [.preload] }
        task.cancel()
        #expect(await task.value == .skipped)
        #expect(await pool.waiterCount(for: request) == 0)
        #expect(cache.image(for: request.url, maximumPixelSize: request.maximumPixelSize) == nil)
        #expect(!cache.isKnownMissing(request.url, ifGeneration: gen))
        await pool.removeAll()
        #expect(await pool.preloadIfIdle(request, generation: gen) == .skipped)
        #expect(await origin.calls.count == 1)
    }

    @Test func confirmedMissSingleSlotAndNonPublicArtworkDoNotSpeculate() async throws {
        let cache = SecureArtworkMemoryCache()
        let gen = cache.generation
        let request = try #require(plan(items)?.request)
        let origin = Origin()
        await origin.release()
        let pool = Pool(cache: cache, loadForPurpose: { _, _, mode in
            try await origin.fetch(mode)
            throw URLError(.fileDoesNotExist)
        })
        let signed = Pool.Request(url: request.url.appending(queryItems: [.init(name: "x", value: "1")]), maximumPixelSize: 512)
        #expect(await pool.preloadIfIdle(signed, generation: gen) == .skipped)
        let single = Pool(cache: cache, maximumConcurrentRequests: 1) { _ in
            Issue.record("Preload occupied the last available worker")
            throw CancellationError()
        }
        #expect(await single.preloadIfIdle(request, generation: gen) == .skipped)
        #expect(await pool.preloadIfIdle(request, generation: gen) == .skipped)
        #expect(await pool.preloadIfIdle(request, generation: gen) == .skipped)
        #expect(cache.isKnownMissing(request.url, ifGeneration: gen))
        #expect(await origin.calls == [.preload])
    }

    #if canImport(UIKit)
    private func render(_ view: some View, _ name: String, width: CGFloat, size: DynamicTypeSize = .large) throws -> CGImage {
        let content = view.fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .topLeading).background(.black)
            .environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
        let image = try #require(ImageRenderer(content: content).cgImage)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_FEATURED_PRELOAD_QA"] {
            let png = try #require(UIImage(cgImage: image).pngData())
            try png.write(to: URL(fileURLWithPath: path).appending(path: name + ".png"))
        }
        return image
    }

    private func greenArea(_ image: CGImage) throws -> Int {
        let stride = image.width * 4
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return Swift.stride(from: 0, to: image.height * stride, by: 4).filter {
            data[$0] < 50 && data[$0 + 1] > 155 && data[$0 + 2] < 130
        }.count
    }

    @Test func preloadedBackdropAndPosterPaintOnFirstRenderWithoutAnyTask() async throws {
        let cache = SecureArtworkMemoryCache.shared
        for stacked in [false, true] {
            var choices = items
            let target = stacked ? 2 : 1
            if stacked { choices[target].posterPath = "/\(UUID()).jpg" }
            else { choices[target].backdropPath = "/\(UUID()).jpg" }
            let plan = try #require(plan(choices, index: target - 1, generation: cache.generation))
            let preview = choices[target]
            let card = FeaturedHeroView(item: preview, height: 340, stacksInformation: stacked, onPlay: {}, onShowInfo: {})
            let width: CGFloat = stacked ? 440 : 940
            let size: DynamicTypeSize = stacked ? .accessibility5 : .large
            let name = stacked ? "stacked" : "wide"
            let cold = try render(card, name + "-cold", width: width, size: size)
            let image = try bitmap(poster: stacked)
            let pool = Pool(cache: cache) { _ in image }
            await plan.prepare(in: pool, delay: .zero) { plan }
            let warm = try render(card, name + "-ready", width: width, size: size)
            #expect(cold.height == warm.height)
            #expect(try greenArea(cold) < 100)
            #expect(try greenArea(warm) > 8_000)
            let identity = SecureArtworkPresentation.Identity(url: plan.request.url,
                maximumPixelSize: plan.request.maximumPixelSize, generation: cache.generation)
            let paint = SecureArtworkPresentation().paint(for: identity, cache: cache, alternateSizes: [])
            #expect(paint.followUp == .retain)
            #expect(paint.pixelSize == CGSize(width: image.width, height: image.height))
        }
    }

    private struct ReadableSwitch: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack {
                configuration.label.fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(configuration.isOn ? "On" : "Off").fixedSize()
            }
        }
    }

    @Test func deviceControlWrapsInsteadOfTruncatingTheExplanation() throws {
        func capture(_ enabled: Bool, _ size: DynamicTypeSize, _ name: String) throws -> CGImage {
            try render(AppearanceSmartPreloading(enabled: .constant(enabled)).toggleStyle(ReadableSwitch()).padding(),
                       name, width: 440, size: size)
        }
        let on = try capture(true, .large, "enabled")
        let off = try capture(false, .large, "disabled")
        let large = try capture(false, .accessibility5, "accessible")
        #expect(on.height == off.height)
        #expect(large.height > off.height)
    }
    #endif
}
