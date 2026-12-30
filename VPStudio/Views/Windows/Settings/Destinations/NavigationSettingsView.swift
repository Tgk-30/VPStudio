import SwiftUI

struct NavigationSettingsView: View {
    @Environment(\.vpLanguage) private var navText
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let store: VPNavigationStore
    @State private var savingLayout = false
    @State private var errorMessage: String?
    @VPConfirmation private var confirmingRestore = false

    init(store: VPNavigationStore = .shared) { self.store = store }

    var body: some View {
        ScrollViewReader { proxy in
            VPPageShell(title: "Navigation", subtitle: "Put your destinations where you want them.", bottomContentPadding: 180, suppressesBackgroundMaterial: true) {
                HStack {
                    ForEach(["Layout", "Startup", "Menu items"], id: \.self) { section in
                        Button(section) { proxy.scrollTo(section, anchor: .top) }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(VPColor.warning)
                }
                if !store.canSave {
                    Text("Saved navigation could not be read by this version. It is untouched. Restore navigation defaults to edit again.")
                        .foregroundStyle(VPColor.warning)
                }
                layout.id("Layout")
                startup.id("Startup")
                menuItems.id("Menu items")
                VPCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Button("Restore Navigation Defaults", role: .destructive) { confirmingRestore = true }
                            .buttonStyle(VPButtonStyle(kind: .destructive))
                            .disabled(savingLayout)
                            .accessibilityIdentifier("navigation.restore")
                        Text("Only navigation choices and placement are reset. Appearance, accounts, playback, downloads and watch history are kept.")
                            .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    }
                }
            }
        }
        .navigationTitle("")
        .vpConfirmationReplay($confirmingRestore)
        .alert("Restore navigation defaults?", isPresented: $confirmingRestore.presentation) {
            Button("Restore Navigation Defaults", role: .destructive) { saveLayout(.bottomTabBar, restoring: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Appearance, accounts, playback preferences, downloads and watch history are kept.") }
    }

    private var layout: some View {
        VStack(alignment: .leading, spacing: 12) {
            VPSectionHeader(title: "Layout", systemImage: "sidebar.left")
            VPCard {
                // Leading, so stacked rows at accessibility sizes don't centre.
                VStack(alignment: .leading, spacing: 16) {
                    row("Position", value: appState.navigationLayout.displayName) {
                        VPPicker("Position", selection: Binding(get: { appState.navigationLayout }, set: { saveLayout($0) })) {
                            ForEach(NavigationLayout.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }.disabled(savingLayout).accessibilityIdentifier("navigation.position")
                    }
                    choice("Labels", keyPath: \.labels)
                    choice("Surface", keyPath: \.surface)
                    Text("Auto shows labels in the bottom bar and on sidebar hover. At accessibility text sizes, Auto switches to a labeled sidebar. Choose Labels or Icons to keep your preferred position.")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
            }
        }
    }

    private var startup: some View {
        VStack(alignment: .leading, spacing: 12) {
            VPSectionHeader(title: "Startup", systemImage: "house")
            VPCard {
                VStack(alignment: .leading, spacing: 12) {
                    row("Start screen", value: startScreenTitle) {
                        VPPicker("Start screen", selection: Binding(get: { store.preferences.start ?? "last" }, set: { value in
                            store.update { $0.start = value == "last" ? nil : value }
                        })) {
                            Text("Last used").tag("last")
                            ForEach(SidebarTab.allCases.filter { store.preferences.isVisible($0) }) { tab in
                                Text(navText.title(tab)).tag(tab.navigationKey)
                            }
                        }.disabled(!store.canSave).accessibilityIdentifier("navigation.start")
                    }
                    Text("Applied when the app starts, not when you return from a movie. Hiding your chosen start screen switches this back to Last used.")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
            }
        }
    }

    private var menuItems: some View {
        VStack(alignment: .leading, spacing: 12) {
            VPSectionHeader(title: "Menu items", systemImage: "list.bullet")
            Text("Reorder the main destinations. Hiding an item only removes its shortcut; it does not delete any content. Watchlist, Favorites and History remain in Library.")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            VPCard {
                VStack(spacing: 12) {
                    ForEach(Array(store.preferences.order.enumerated()), id: \.element) { index, key in
                        if let tab = SidebarTab.navigationTab(key) {
                            menuRow(tab, index: index)
                        }
                    }
                    Divider()
                    menuRow(.environments)
                    Divider()
                    Label("Settings · Always shown", systemImage: SidebarTab.settings.icon)
                        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                        .accessibilityIdentifier("navigation.pinned.settings")
                }
            }
        }
    }

    private func menuRow(_ tab: SidebarTab, index: Int? = nil) -> some View {
        let stack = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return stack {
            Toggle(isOn: Binding(get: { store.preferences.isVisible(tab) }, set: { visible in store.update { $0.setVisible(visible, for: tab) } })) {
                Label(navText.title(tab), systemImage: tab.icon)
            }
            .disabled(!store.canSave)
            .accessibilityIdentifier("navigation.visible.\(tab.navigationKey)")
            if let index {
                HStack(spacing: 8) {
                    moveButton(tab, offset: -1, disabled: index == 0)
                    moveButton(tab, offset: 1, disabled: index == store.preferences.order.count - 1)
                }
            }
        }.frame(minHeight: VPSpace.minTapTarget)
    }

    private func moveButton(_ tab: SidebarTab, offset: Int, disabled: Bool) -> some View {
        Button { store.update { $0.move(tab, by: offset) } } label: {
            Image(systemName: offset < 0 ? "arrow.up" : "arrow.down")
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered).disabled(disabled || !store.canSave)
        .accessibilityLabel("Move \(navText.title(tab)) \(offset < 0 ? "up" : "down")")
        .accessibilityIdentifier("navigation.move.\(tab.navigationKey).\(offset)")
    }

    /// The picker carries the row's name and current value for VoiceOver.
    /// Before, it read "Position, Position" and the value was a separate element.
    private func row<C: View>(_ title: String, value: String, @ViewBuilder content: () -> C) -> some View {
        let stack = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 16))
        return stack {
            Text(title).font(VPFont.body).accessibilityHidden(true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 16) }
            content().accessibilityLabel(title).accessibilityValue(value)
        }.frame(minHeight: VPSpace.minTapTarget)
    }

    private var startScreenTitle: String {
        guard let key = store.preferences.start,
              let tab = SidebarTab.allCases.first(where: { $0.navigationKey == key }) else { return "Last used" }
        return navText.title(tab)
    }

    private func choice<C: VPAppearanceChoice>(_ title: String, keyPath: WritableKeyPath<VPNavigationPreferences, C>) -> some View {
        row(title, value: store.preferences[keyPath: keyPath].title) {
            VPPicker(title, selection: Binding(get: { store.preferences[keyPath: keyPath] }, set: { next in store.update { $0[keyPath: keyPath] = next } })) {
                ForEach(Array(C.allCases), id: \.self) { Text($0.title).tag($0) }
            }.disabled(!store.canSave).accessibilityIdentifier("navigation.\(title.lowercased())")
        }
    }

    private func saveLayout(_ layout: NavigationLayout, restoring: Bool = false) {
        guard !savingLayout else { return }
        savingLayout = true
        errorMessage = nil
        Task { @MainActor in
            defer { savingLayout = false }
            do {
                try await appState.settingsManager.setString(key: SettingsKeys.navigationLayout, value: layout.rawValue)
                if restoring { store.restoreDefaults() }
                appState.navigationLayout = layout
            } catch {
                errorMessage = "Navigation placement was not saved. Your previous choices are kept. Try again."
            }
        }
    }
}
