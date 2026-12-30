import SwiftUI
import Combine

/// A projection, not a rewrite of the viewer's saved navigation or playback settings.
enum BrowsingExperience: String, CaseIterable, Sendable {
    case simple, advanced

    func navigation(_ saved: VPNavigationPreferences) -> VPNavigationPreferences {
        guard self == .simple else { return saved }
        var copy = saved
        copy.setVisible(false, for: .calendar)
        return copy
    }

    func allows(_ destination: SettingsDestination) -> Bool {
        switch destination {
        case .indexers, .debridCloud, .ai, .testMode: self == .advanced
        default: true
        }
    }

    func groups(matching query: String, pinsAppearance: Bool, recent: SettingsDestination?) -> [SettingsDestinationGroup] {
        SettingsNavigationCatalog.groups(matching: query).compactMap { group in
            let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let rows = group.destinations.filter {
                allows($0) && $0 != .resetData && $0 != recent && !(pinsAppearance && $0 == .appearance)
                    && (searching || $0.showsInBrowseList)
            }
            return rows.isEmpty ? nil : SettingsDestinationGroup(category: group.category, destinations: rows)
        }
    }

    static func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy {
            "simple advanced experience mode".localizedStandardContains(String($0))
        }
    }
}

extension EnvironmentValues {
    @Entry var browsingExperience: BrowsingExperience = .advanced
}

@MainActor @Observable
final class BrowsingExperienceStore {
    static let storageKey = "browsing_experience_v1"

    enum Source: Equatable {
        case loading, unavailable, local(BrowsingExperience), shared(YAWFProfileExperience?)

        var mode: BrowsingExperience {
            switch self {
            case .local(let value): value
            case .shared(let profile): profile?.simpleMode == true ? .simple : .advanced
            default: .advanced
            }
        }

        var editable: Bool {
            switch self {
            case .local: true
            case .shared(let profile): profile?.canChange == true
            default: false
            }
        }
    }

    private var revision = UUID()
    private var feed: YAWFExperienceFeed?
    private var device: Source = .loading
    private(set) var isWorking = false
    private(set) var failed = false

    var source: Source {
        if let feed { return .shared(feed.current) }
        return device
    }

    func invalidate() {
        revision = UUID()
        feed = nil
        device = .loading
        isWorking = false
        failed = false
    }

    // Match browserMetadataConfiguration without initiating a login or a catalog fetch.
    private func read(_ settings: SettingsManager, client: YAWFStreamClient) async throws -> Source {
        if try await settings.getBool(key: SettingsKeys.yawfStreamEnabled),
           try await !settings.hasMetadataProviderConfiguration(),
           try await !settings.getBool(key: SettingsKeys.guestModeEnabled) {
            return .shared(client.experienceFeed.current)
        }
        let raw = try await settings.getString(key: Self.storageKey)
        guard let mode = BrowsingExperience(rawValue: raw ?? "advanced") else { return .unavailable }
        return .local(mode)
    }

    func load(_ settings: SettingsManager, client: YAWFStreamClient, retry: Bool = false) async {
        revision = UUID()
        let ticket = revision
        isWorking = true
        failed = false
        defer { if ticket == revision { isWorking = false } }
        do {
            let value = try await read(settings, client: client)
            guard ticket == revision, !Task.isCancelled else { return }
            if case .shared = value {
                feed = client.experienceFeed
                if retry { try await client.reloadProfileExperience() }
            } else {
                feed = nil
                device = value
            }
        } catch {
            guard ticket == revision, !Task.isCancelled else { return }
            feed = nil
            device = .unavailable
            failed = true
        }
    }

    func select(_ mode: BrowsingExperience, from displayed: Source,
                settings: SettingsManager, client: YAWFStreamClient) async {
        guard displayed.editable, source == displayed, displayed.mode != mode, !isWorking else { return }
        let ticket = revision
        isWorking = true
        failed = false
        defer { if ticket == revision { isWorking = false } }
        do {
            let current = try await read(settings, client: client)
            guard ticket == revision, !Task.isCancelled else { return }
            guard current == displayed else {
                await load(settings, client: client)
                return
            }
            switch displayed {
            case .local:
                try await settings.setString(key: Self.storageKey, value: mode.rawValue)
                if ticket == revision { device = .local(mode) }
            case .shared(let profile?):
                try await client.saveProfileExperience(simpleMode: mode == .simple, from: profile)
            default: return
            }
        } catch {
            if ticket == revision { failed = true }
        }
    }
}

struct BrowsingExperienceHost: ViewModifier {
    @Environment(AppState.self) private var state
    let disablesAutomaticTasks: Bool
    @State private var revision = UUID()

    private struct Update: Equatable {
        let ready: Bool
        let revision: UUID
    }

    func body(content: Content) -> some View {
        let store = state.browsingExperience
        let mode = store.source.mode
        let ready = !disablesAutomaticTasks && !state.isBootstrapping &&
            !state.isResettingAllData && !state.isSwitchingYAWFViewingProfile
        content
            .environment(\.browsingExperience, mode)
            .modifier(NavigationLanguageHost(ready: ready))
            .task(id: Update(ready: ready, revision: revision)) {
                guard ready else { return }
                await store.load(state.settingsManager, client: state.yawfStreamClient)
            }
            .onReceive(NotificationCenter.default.publisher(for: .metadataProviderDidChange)
                .merge(with: NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange),
                       NotificationCenter.default.publisher(for: .guestModeDidChange, object: state))) { _ in
                revision = UUID()
            }
            .onChange(of: mode == .simple && state.selectedTab == .calendar, initial: true) { _, hidden in
                guard hidden else { return }
                state.selectedTab = mode.navigation(VPNavigationStore.shared.preferences).startupTab(lastSelected: nil)
            }
    }
}
