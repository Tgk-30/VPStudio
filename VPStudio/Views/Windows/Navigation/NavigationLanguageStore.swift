import SwiftUI

@Observable @MainActor
final class NavigationLanguageStore {
    static let key = "navigation_language_v1"

    private struct DeviceChoice: Codable {
        var language = NavigationLanguage.system.rawValue
        var follow = false
    }

    /// Bind actions to the viewer and choice actually displayed. A late tap
    /// after switching profiles cannot become an edit for the next viewer.
    struct Display: Equatable {
        let viewer: YAWFProfileExperience?
        let follows: Bool
        let language: NavigationLanguage
        let canChoose: Bool
        let canFollow: Bool
    }

    private var device = DeviceChoice()
    private var loaded = false
    private var viewer: YAWFProfileExperience?
    private var shared: NavigationLanguage?
    private var revision = UUID()
    private(set) var failed = false
    private(set) var busy = false

    func display(for current: YAWFProfileExperience?) -> Display {
        let follows = device.follow && current != nil
        let confirmed = current == viewer && follows ? shared : nil
        let fallback = NavigationLanguage(rawValue: device.language) ?? .system
        let ready = loaded && !busy && viewer == current
        return .init(viewer: current, follows: follows, language: confirmed ?? fallback,
                     canChoose: ready && (!follows || (confirmed != nil && current?.canChange == true)),
                     canFollow: ready && current != nil)
    }

    func invalidate() {
        revision = UUID()
        loaded = false
        device = DeviceChoice()
        viewer = nil
        shared = nil
        failed = false
        busy = false
    }

    func restore(for current: YAWFProfileExperience?, settings: SettingsManager, client: YAWFStreamClient) async {
        let ticket = UUID()
        revision = ticket
        if viewer != current { shared = nil }
        viewer = current
        busy = true
        failed = false
        defer { if ticket == revision { busy = false } }
        do {
            let raw = try await settings.getString(key: Self.key)
            let choice = try raw.map { try JSONDecoder().decode(DeviceChoice.self, from: Data($0.utf8)) } ?? DeviceChoice()
            guard NavigationLanguage(rawValue: choice.language) != nil else { throw CatalogLocaleError.changed }
            guard ticket == revision, !Task.isCancelled else { return }
            device = choice
            loaded = true
            if choice.follow, let current {
                let language = try await client.profileLanguage(for: current)
                guard ticket == revision, !Task.isCancelled else { return }
                shared = language
            }
        } catch {
            guard ticket == revision, !Task.isCancelled else { return }
            failed = true
            shared = nil
        }
    }

    enum Edit { case follow(Bool), choose(NavigationLanguage) }

    func apply(_ edit: Edit, from displayed: Display, settings: SettingsManager, client: YAWFStreamClient) async {
        guard !busy, displayed == display(for: viewer) else { return }
        let ticket = revision
        busy = true
        failed = false
        defer { if ticket == revision { busy = false } }
        do {
            var next = device
            var profileLanguage: NavigationLanguage?
            switch edit {
            case .follow(let follow):
                guard displayed.canFollow, let viewer, displayed.follows != follow else { return }
                if follow { profileLanguage = try await client.profileLanguage(for: viewer) }
                next.follow = follow
            case .choose(let language):
                guard displayed.canChoose, displayed.language != language else { return }
                if displayed.follows, let viewer {
                    try await client.changeProfileLanguage(language, replacing: displayed.language, for: viewer)
                    if ticket == revision { shared = language }
                    return
                }
                next.language = language.rawValue
            }
            guard ticket == revision, !Task.isCancelled else { return }
            let data = try JSONEncoder().encode(next)
            try await settings.setString(key: Self.key, value: String(decoding: data, as: UTF8.self))
            guard ticket == revision else { return }
            device = next
            shared = profileLanguage
        } catch {
            guard ticket == revision else { return }
            failed = true
            if displayed.follows { shared = nil }
        }
    }
}

extension BrowsingExperienceStore.Source {
    var languageViewer: YAWFProfileExperience? {
        if case .shared(let viewer) = self { return viewer }
        return nil
    }
}

struct NavigationLanguageHost: ViewModifier {
    @Environment(AppState.self) private var state
    let ready: Bool

    private struct Scope: Equatable {
        let ready: Bool
        let viewer: YAWFProfileExperience?
    }

    func body(content: Content) -> some View {
        let viewer = state.browsingExperience.source.languageViewer
        let store = state.navigationLanguage
        let language = store.display(for: viewer).language.resolved()
        content
            .environment(\.vpLanguage, language)
            .environment(\.layoutDirection, language.direction)
            .task(id: Scope(ready: ready, viewer: viewer)) {
                guard ready else { return }
                await store.restore(for: viewer, settings: state.settingsManager, client: state.yawfStreamClient)
            }
    }
}

/// The bars outside the window's edge are drawn in views of their own. The language reaches them, the window's
/// reading direction does not, so an Arabic bar kept the order of an English one (U58).
struct NavigationLanguageDirection: ViewModifier {
    @Environment(\.vpLanguage) private var language

    func body(content: Content) -> some View {
        content.environment(\.layoutDirection, language.direction)
    }
}

/// The player uses the navigation language for its dock text. Transport stays
/// left-to-right, matching Apple's guidance that playback time isn't mirrored.
struct PlayerLanguageHost: ViewModifier {
    @Environment(AppState.self) private var state

    func body(content: Content) -> some View {
        let viewer = state.browsingExperience.source.languageViewer
        content.environment(\.vpLanguage, state.navigationLanguage.display(for: viewer).language.resolved())
    }
}
