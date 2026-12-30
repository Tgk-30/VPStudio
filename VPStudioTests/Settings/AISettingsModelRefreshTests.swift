import SwiftUI
import UIKit
import Testing
@testable import VPStudio

#if os(visionOS)
/// Choosing another provider on the AI settings page loads that provider's
/// model list, and supersedes a list still loading for the previous one: a
/// late reply from the old provider is dropped, never applied to its picker.
/// The model lists come from an injected fetcher, so nothing reaches the network.
@MainActor
@Suite("AI settings model refresh", .serialized)
struct AISettingsModelRefreshTests {
    /// Scripted model lists. The first Anthropic list is held until released
    /// and then delivered anyway (as a request that ignores cancellation
    /// would); later Anthropic lists are held until the test ends.
    actor ScriptedModelLists {
        private(set) var calls: [AIProviderKind] = []
        private(set) var lateListDelivered = false
        private var firstAnthropic: CheckedContinuation<Void, Never>?
        private var firstReleased = false
        private var parked: [CheckedContinuation<Void, Never>] = []

        static let fresh = AIModelDefinition(id: "openai-fresh-model", displayName: "Fresh OpenAI Model", provider: .openAI,
                                             inputCostPer1MTokens: 0, outputCostPer1MTokens: 0, maxContextTokens: 8_000,
                                             isDefault: false)
        static let late = AIModelDefinition(id: "anthropic-late-model", displayName: "Late Anthropic Model",
                                            provider: .anthropic, inputCostPer1MTokens: 0, outputCostPer1MTokens: 0,
                                            maxContextTokens: 8_000, isDefault: false)

        func fetch(_ provider: AIProviderKind, _ credential: String) async -> [AIModelDefinition] {
            calls.append(provider)
            switch provider {
            case .openAI:
                return [Self.fresh]
            case .anthropic where calls.filter({ $0 == .anthropic }).count == 1:
                if !firstReleased { await withCheckedContinuation { firstAnthropic = $0 } }
                lateListDelivered = true
                return [Self.late]
            default:
                await withCheckedContinuation { parked.append($0) }
                return []
            }
        }

        func releaseFirstAnthropicList() {
            firstReleased = true
            firstAnthropic?.resume()
            firstAnthropic = nil
        }

        func releaseAll() {
            releaseFirstAnthropicList()
            parked.forEach { $0.resume() }
            parked.removeAll()
        }
    }

    private func poll(timeout: Duration = .seconds(5), _ condition: () async -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while await !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private func element(_ prefix: String, in host: SwiftUIViewDiagnosticHost.LiveHost) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first { ($0.accessibilityLabel ?? "").hasPrefix(prefix) }
    }

    /// Chooses `option` in the picker labelled `picker` the way VoiceOver
    /// would: adjust it if it is adjustable, otherwise open it and activate
    /// the option in the menu it presents (searched in every window).
    private func choose(_ option: String, in picker: String,
                        host: SwiftUIViewDiagnosticHost.LiveHost) async throws -> Bool {
        guard let control = element(picker, in: host) else { return false }
        // This host reads a picker as one label: "Title, Selected option".
        if (control.accessibilityLabel ?? "").hasSuffix(", " + option) { return true }
        if control.accessibilityTraits.contains(.adjustable) {
            for step in 0..<20 {
                if step < 10 { control.accessibilityIncrement() } else { control.accessibilityDecrement() }
                try await Task.sleep(for: .milliseconds(100))
                if (element(picker, in: host)?.accessibilityValue ?? "").hasPrefix(option) { return true }
            }
        }
        // A menu-style picker is a button carrying a UIMenu: send the option's own action,
        // which is what choosing it from the opened menu does.
        if let (button, action) = menuAction(option, in: host.rootView) {
            button.sendAction(action)
            return try await poll(timeout: .seconds(2)) {
                (self.element(picker, in: host)?.accessibilityLabel ?? "").hasSuffix(", " + option)
                    || (self.element(picker, in: host)?.accessibilityValue ?? "").hasPrefix(option)
            }
        }
        _ = control.accessibilityActivate()
        // The menu is presented outside the page: look in every other window, and in
        // anything the page presented, for the option (the page itself also shows the
        // provider's name as a section title, so the page's own window is skipped).
        let pageWindow = host.rootView.window
        return try await poll(timeout: .seconds(3)) {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            var roots: [UIView] = windows.filter { !$0.isHidden && $0 !== pageWindow }
            var presented = pageWindow?.rootViewController?.presentedViewController
            while let controller = presented {
                if controller.isViewLoaded { roots.append(controller.view) }
                presented = controller.presentedViewController
            }
            for root in roots {
                if let item = SwiftUIViewDiagnosticHost.elements(root).first(where: {
                    let label = $0.accessibilityLabel ?? ""
                    return label == option || label.hasPrefix(option + ",")
                }), item.accessibilityActivate() {
                    return true
                }
            }
            return false
        }
    }

    /// Buttons under `root` whose menu offers an action titled `option`.
    private func menuAction(_ option: String, in root: UIView) -> (UIButton, UIAction)? {
        func actions(_ menu: UIMenu) -> [UIAction] {
            menu.children.flatMap { element -> [UIAction] in
                if let action = element as? UIAction { return [action] }
                if let submenu = element as? UIMenu { return actions(submenu) }
                return []
            }
        }
        func visit(_ view: UIView) -> (UIButton, UIAction)? {
            if let button = view as? UIButton, let menu = button.menu,
               let action = actions(menu).first(where: { $0.title == option }) { return (button, action) }
            for child in view.subviews { if let found = visit(child) { return found } }
            return nil
        }
        return visit(root)
    }

    /// Every menu under the page with its option titles (for a failure message).
    private func menus(in root: UIView) -> [String] {
        func describe(_ view: UIView) -> [String] {
            var found: [String] = []
            if let control = view as? UIControl {
                let menu = (control as? UIButton)?.menu
                if menu != nil || control.showsMenuAsPrimaryAction || control.contextMenuInteraction != nil {
                    found.append("\(type(of: control)) '\(control.accessibilityLabel ?? "")' menu=\(menu?.children.map { ($0 as? UIAction)?.title ?? String(describing: type(of: $0)) } ?? [])")
                }
            }
            return found + view.subviews.flatMap(describe)
        }
        return describe(root)
    }

    /// What the windows outside the page show (for a failure message).
    private func otherWindowsText(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> [String] {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.filter { !$0.isHidden && $0 !== host.rootView.window }
            .flatMap { SwiftUIViewDiagnosticHost.collectText($0) }
    }

    /// The selected model, read from the picker's label ("Model, <selection>").
    private func modelPicker(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> String {
        let label = SwiftUIViewDiagnosticHost.elements(host.rootView)
            .first { ($0.accessibilityLabel ?? "").hasPrefix("Model, ") }?.accessibilityLabel ?? ""
        return String(label.dropFirst("Model, ".count))
    }

    private func diagnostics(_ picker: String, _ host: SwiftUIViewDiagnosticHost.LiveHost) -> String {
        let control = element(picker, in: host)
        return "picker=\(String(describing: control?.accessibilityLabel)) value=\(String(describing: control?.accessibilityValue)) "
            + "traits=\(String(describing: control?.accessibilityTraits.rawValue)) text=\(host.accessibleText()) "
            + "other windows=\(otherWindowsText(host)) class=\(control.map { String(describing: type(of: $0)) } ?? "-") "
            + "menus=\(menus(in: host.rootView))"
    }

    @Test func choosingAProviderLoadsItsModelsAndDropsTheOldProvidersLateList() async throws {
        let lists = ScriptedModelLists()
        defer { Task { await lists.releaseAll() } }
        let database = try DatabaseManager(inMemoryNamed: "ai-model-refresh-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let anthropicDefault = try #require(AIModelCatalog.defaultModel(for: .anthropic))
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            AISettingsView(initialAnthropicKey: "sk-ant-refresh-fixture", initialOpenAIKey: "sk-openai-refresh-fixture",
                           initialSelectedProvider: .openAI, initialPreferredProvider: .openAI,
                           disablesAutomaticTasks: true,
                           modelFetcher: AIModelListFetcher { provider, key in await lists.fetch(provider, key) })
        }.environment(state), height: 3_000)
        defer { host.close() }
        let picker = "Provider to Configure"
        #expect(try await poll { self.element(picker, in: host) != nil }, "\(host.accessibleText())")
        #expect(await lists.calls.isEmpty, "a list loaded before any choice")

        // Anthropic: its list starts loading and is held.
        #expect(try await choose("Anthropic Claude", in: picker, host: host), "\(diagnostics(picker, host))")
        #expect(try await poll { await lists.calls == [.anthropic] })

        // OpenAI before Anthropic answered: a new fetch, and its list is applied.
        #expect(try await choose("OpenAI", in: picker, host: host), "\(diagnostics(picker, host))")
        #expect(try await poll { await lists.calls == [.anthropic, .openAI] })
        #expect(try await poll { self.modelPicker(host).hasPrefix("Fresh OpenAI Model") },
                "the OpenAI list was not applied: \(host.accessibleText())")

        // Anthropic's late list arrives after it was superseded.
        await lists.releaseFirstAnthropicList()
        #expect(try await poll { await lists.lateListDelivered })
        try await Task.sleep(for: .milliseconds(300))

        // Back on Anthropic (its new fetch is held), the picker still has the
        // catalog list: the late list was dropped.
        #expect(try await choose("Anthropic Claude", in: picker, host: host), "\(diagnostics(picker, host))")
        #expect(try await poll { await lists.calls == [.anthropic, .openAI, .anthropic] })
        let model = modelPicker(host)
        #expect(!model.contains("Late Anthropic Model"), "a superseded reply was applied: \(model)")
        #expect(model.hasPrefix(anthropicDefault.displayName), "\(model) / \(host.accessibleText())")
    }
}
#endif
