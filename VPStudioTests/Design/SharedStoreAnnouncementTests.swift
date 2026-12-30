import Foundation
import Observation
import Testing
@testable import VPStudio

/// The appearance and navigation stores are read by almost every view body.
/// They used to tell observers of a change while still inside their lock: from
/// another thread, the observer waited for SwiftUI's update lock while a body
/// holding that lock waited for the store's (the deadlock of Turn AE, found in
/// the profile feed). `ui` below stands in for SwiftUI's lock.
@Suite("Shared store announcements")
struct SharedStoreAnnouncementTests {
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var allOnMain = true
        func record() { lock.withLock { count += 1; allOnMain = allOnMain && Thread.isMainThread } }
        var times: Int { lock.withLock { count } }
        var onMain: Bool { lock.withLock { allOnMain } }
    }

    private func defaults() -> (UserDefaults, String) {
        let name = "SharedStoreAnnouncementTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    /// A body holds `ui` and reads the store while another thread changes it.
    /// Returns whether both finished.
    private func bodyReadsWhileAnotherThreadChanges(
        observe: (@escaping @Sendable () -> Void) -> Void,
        read: @escaping @Sendable () -> Void, change: @escaping @Sendable () -> Void
    ) -> (bodyFinished: Bool, changeFinished: Bool) {
        let ui = NSLock()
        let observerEntered = DispatchSemaphore(value: 0)
        observe {
            observerEntered.signal()
            ui.lock(); ui.unlock()
        }
        let holdsUI = DispatchSemaphore(value: 0), bodyDone = DispatchSemaphore(value: 0), changeDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            ui.lock()
            holdsUI.signal()
            // Before the fix the changing thread is now inside the store's lock, in the observer, waiting for `ui`.
            _ = observerEntered.wait(timeout: .now() + .milliseconds(500))
            read() // and this waited for the store's lock forever
            ui.unlock()
            bodyDone.signal()
        }
        holdsUI.wait()
        Thread.detachNewThread { change(); changeDone.signal() }
        let body = bodyDone.wait(timeout: .now() + .seconds(5)) == .success
        let changed = changeDone.wait(timeout: .now() + .seconds(5)) == .success
        return (body, changed)
    }

    // MARK: Lock order

    @Test func anAppearanceChangeFromAnotherThreadWhileABodyReadsFinishes() {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let store = VPAppearanceStore(defaults: suite)
        let result = bodyReadsWhileAnotherThreadChanges(
            observe: { onChange in withObservationTracking({ _ = store.preferences }, onChange: onChange) },
            read: { _ = store.preferences },
            change: { store.update { $0.accent = .cyan } })
        #expect(result.bodyFinished, "the body read the store")
        #expect(result.changeFinished, "the change finished")
        #expect(store.preferences.accent == .cyan)
    }

    @Test func aNavigationChangeFromAnotherThreadWhileABodyReadsFinishes() {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let store = VPNavigationStore(defaults: suite)
        let result = bodyReadsWhileAnotherThreadChanges(
            observe: { onChange in withObservationTracking({ _ = store.preferences }, onChange: onChange) },
            read: { _ = store.preferences },
            change: { store.update { $0.start = "library" } })
        #expect(result.bodyFinished, "the body read the store")
        #expect(result.changeFinished, "the change finished")
        #expect(store.preferences.start == "library")
    }

    // MARK: Where observers hear of it

    @Test @MainActor func aChangeOnTheMainActorIsAnnouncedBeforeTheCallReturns() {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let appearance = VPAppearanceStore(defaults: suite, announcesOnMainActor: true)
        let navigation = VPNavigationStore(defaults: suite, announcesOnMainActor: true)
        let seen = Seen()
        withObservationTracking { _ = appearance.preferences } onChange: { seen.record() }
        withObservationTracking { _ = navigation.preferences } onChange: { seen.record() }
        appearance.update { $0.accent = .cyan }
        #expect(seen.times == 1)
        navigation.update { $0.start = "search" }
        #expect(seen.times == 2)
        #expect(seen.onMain)
    }

    @Test @MainActor func anEditThatChangesNothingIsNotAnnounced() {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let appearance = VPAppearanceStore(defaults: suite)
        let navigation = VPNavigationStore(defaults: suite)
        let seen = Seen()
        withObservationTracking { _ = appearance.preferences } onChange: { seen.record() }
        withObservationTracking { _ = navigation.preferences } onChange: { seen.record() }
        let accent = appearance.preferences.accent
        let kept = appearance.update { $0.accent = accent }
        let keptStart = navigation.update { $0.start = nil }
        appearance.reload(); navigation.reload()
        #expect(kept && keptStart)
        #expect(seen.times == 0)
    }

    /// The app's shared stores: a change made away from the main actor (which
    /// Debug builds stop, and Release builds do not) is readable at once and
    /// announced on the main actor, never on the changing thread.
    @Test @MainActor func aChangeFromAnotherThreadIsReadableAtOnceAndAnnouncedOnTheMainActor() async {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let appearance = VPAppearanceStore(defaults: suite, announcesOnMainActor: true)
        let navigation = VPNavigationStore(defaults: suite, announcesOnMainActor: true)
        let seen = Seen()
        withObservationTracking { _ = appearance.preferences } onChange: { seen.record() }
        withObservationTracking { _ = navigation.preferences } onChange: { seen.record() }
        // The changing thread reports what it saw before the main actor gets a turn.
        let done = Seen(), announcedOnChangingThread = Seen()
        Thread.detachNewThread {
            appearance.update { $0.accent = .cyan }
            navigation.update { $0.start = "downloads" }
            if seen.times > 0 { announcedOnChangingThread.record() }
            done.record()
        }
        // Wait without giving up the main actor: the announcements need it, so none can have run yet.
        let deadline = Date().addingTimeInterval(5)
        while done.times == 0, Date() < deadline { usleep(2_000) }
        #expect(done.times == 1)
        #expect(appearance.preferences.accent == .cyan)
        #expect(navigation.preferences.start == "downloads")
        #expect(announcedOnChangingThread.times == 0 && seen.times == 0, "nothing was announced on the changing thread")
        for _ in 0..<200 where seen.times < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(seen.times == 2)
        #expect(seen.onMain)
    }

    @Test @MainActor func aPresetAnnouncesOnceAndAnObserverReadsTheFinishedLook() throws {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let store = VPAppearanceStore(defaults: suite)
        let preset = try #require(VPInterfacePreset.allCases.first { $0.preferences != store.preferences })
        let seen = Seen(), sawFinishedLook = Seen()
        withObservationTracking { _ = store.preferences } onChange: {
            seen.record()
            // Told after the edit, outside the store's lock: reading back gives the new look.
            if store.preferences == preset.preferences { sawFinishedLook.record() }
        }
        let change = store.applyPreset(preset)
        #expect(change?.applied == preset.preferences)
        #expect(seen.times == 1)
        #expect(sawFinishedLook.times == 1)
    }

    // MARK: Unrelated defaults writes

    @Test func anUnrelatedDefaultsWriteIsNotDecodedAgain() throws {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let appearance = VPAppearanceStore(defaults: suite)
        let navigation = VPNavigationStore(defaults: suite)
        appearance.update { $0.accent = .cyan }
        navigation.update { $0.start = "search" }
        appearance.reload(); navigation.reload()   // the first reload after an own edit reads it back once
        let appearanceDecodes = appearance.decodeCount, navigationDecodes = navigation.decodeCount
        for index in 0..<25 {
            suite.set(index, forKey: "unrelated.setting")
            appearance.reload(); navigation.reload()
        }
        #expect(appearance.decodeCount == appearanceDecodes)
        #expect(navigation.decodeCount == navigationDecodes)
        #expect(appearance.preferences.accent == .cyan)
        #expect(navigation.preferences.start == "search")
    }

    @Test func anOutsideWriteIsStillReadEvenWhenItRestoresEarlierBytes() throws {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let appearance = VPAppearanceStore(defaults: suite)
        let navigation = VPNavigationStore(defaults: suite)
        appearance.update { $0.accent = .cyan }
        navigation.update { $0.start = "search" }
        appearance.reload(); navigation.reload()
        let appearanceBytes = try #require(suite.data(forKey: VPAppearanceStore.storageKey))
        let navigationBytes = try #require(suite.data(forKey: VPNavigationStore.storageKey))
        let cyan = appearance.preferences

        // This store edits again; then something else puts the earlier bytes back
        // before any reload has run. The store must not mistake them for bytes it has already read.
        var other = VPAppearancePreferences()
        if other == cyan { other.accent = .amber }
        appearance.update { $0 = other }
        navigation.update { $0.start = "library" }
        suite.set(appearanceBytes, forKey: VPAppearanceStore.storageKey)
        suite.set(navigationBytes, forKey: VPNavigationStore.storageKey)
        appearance.reload(); navigation.reload()
        #expect(appearance.preferences == cyan)
        #expect(navigation.preferences.start == "search")

        // Removal from outside, and unreadable bytes, are both noticed.
        suite.removeObject(forKey: VPAppearanceStore.storageKey)
        suite.set(Data("not json".utf8), forKey: VPNavigationStore.storageKey)
        appearance.reload(); navigation.reload()
        #expect(appearance.preferences == VPAppearancePreferences())
        #expect(appearance.canSave)
        #expect(navigation.preferences == VPNavigationPreferences())
        #expect(!navigation.canSave)
    }

    @Test func aBurstOfOutsideWritesIsFollowedWithoutAnExplicitReload() async throws {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let appearance = VPAppearanceStore(defaults: suite)
        let navigation = VPNavigationStore(defaults: suite)
        func write(start: String, accent: (inout VPAppearancePreferences) -> Void) throws {
            var preferences = VPAppearancePreferences(); accent(&preferences)
            var tabs = VPNavigationPreferences(); tabs.start = start
            suite.set(try JSONEncoder().encode(preferences), forKey: VPAppearanceStore.storageKey)
            suite.set(try JSONEncoder().encode(tabs), forKey: VPNavigationStore.storageKey)
        }
        // Several writes before the main actor runs once: one reload must land on the last.
        try write(start: "search") { $0.accent = .amber }
        try write(start: "library") { $0.accent = .cyan }
        for _ in 0..<300 where navigation.preferences.start != "library" || appearance.preferences.accent != .cyan {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(appearance.preferences.accent == .cyan)
        #expect(navigation.preferences.start == "library")
        // A later write is followed too: the first reload did not close the door behind it.
        try write(start: "downloads") { $0.accent = .amber }
        for _ in 0..<300 where navigation.preferences.start != "downloads" || appearance.preferences.accent != .amber {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(appearance.preferences.accent == .amber)
        #expect(navigation.preferences.start == "downloads")
    }

    @Test @MainActor func theHomeLayoutIsReadAgainOnlyWhenItsOwnKeysChange() throws {
        let (suite, name) = defaults()
        defer { suite.removePersistentDomain(forName: name) }
        let store = DiscoverHomeLayoutStore(defaults: suite)
        let reads = store.readCount
        for index in 0..<25 {
            suite.set(index, forKey: "unrelated.setting")
            store.reload()
        }
        #expect(store.readCount == reads)

        var draft = store.snapshot.layout
        draft.setShown(!draft.isShown(.featured), for: .featured)
        #expect(store.apply(draft, from: store.snapshot, replacingUnreadable: false))
        #expect(store.snapshot.layout == draft)
        let afterApply = store.readCount
        store.reload()
        #expect(store.readCount == afterApply)

        // An outside change to either key is read: the layout itself, and the older catalogue list it falls back to.
        let saved = try #require(suite.data(forKey: DiscoverHomeLayoutStore.storageKey))
        suite.set(Data("not a layout".utf8), forKey: DiscoverHomeLayoutStore.storageKey)
        store.reload()
        #expect(!store.snapshot.canEdit)
        suite.set(saved, forKey: DiscoverHomeLayoutStore.storageKey)
        store.reload()
        #expect(store.snapshot.canEdit && store.snapshot.layout == draft)
        suite.removeObject(forKey: DiscoverHomeLayoutStore.storageKey)
        store.reload()
        let fallback = store.snapshot.layout
        suite.set("", forKey: DiscoverCatalogPreferencesPolicy.storageKey)
        let beforeLegacy = store.readCount
        store.reload()
        #expect(store.readCount == beforeLegacy + 1)
        _ = fallback
    }
}
