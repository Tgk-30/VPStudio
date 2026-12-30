import SwiftUI

struct CatalogLocaleSection: View {
    @Environment(AppState.self) private var state
    @State private var local: CatalogLocale?
    @State private var connected = false
    @State private var profile: YAWFCatalogLocale?
    @State private var working = false
    @State private var revision = UUID()
    @State private var failure: String?
    @State private var selection: Selection?

    private struct Selection: Identifiable {
        let id = UUID()
        let field: CatalogLocaleCard.Field
        let locale: CatalogLocale
        let profile: YAWFCatalogLocale?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            if let local {
                CatalogLocaleCard(title: "On this device", locale: local, editable: !working) { field in
                    selection = Selection(field: field, locale: local, profile: nil)
                }
                .glassSurface(.raised)
            }
            if let profile {
                CatalogLocaleCard(title: "YAWF · \(profile.viewer.displayName)", locale: profile.locale,
                                  editable: profile.canEdit && !working, isProfile: true) { field in
                    selection = Selection(field: field, locale: profile.locale, profile: profile)
                }
                .glassSurface(.raised)
                if !profile.canEdit {
                    Text("These settings are read-only for this profile.").font(VPFont.caption)
                }
            } else if connected {
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    Text("YAWF catalog").font(VPFont.title2)
                    Text("Language and release region follow your active YAWF profile on other devices.")
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    Button("Load Profile Settings", systemImage: "person.crop.circle", action: loadProfile)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(working)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(VPSpace.normal).glassSurface(.raised)
            }
            if working { ProgressView("Checking catalog settings…") }
            if let failure {
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    Label(failure, systemImage: "exclamationmark.circle")
                        .font(VPFont.caption).foregroundStyle(VPColor.warning)
                    Button("Reload Settings", action: reset).buttonStyle(VPButtonStyle(kind: .secondary))
                }
            }
        }
        .task(id: revision) { await loadDevice() }
        .onReceive(NotificationCenter.default.publisher(for: .guestModeDidChange, object: state)) { _ in reset() }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { notification in
            if notification.object as? AppState !== state { reset() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .metadataProviderDidChange)) { notification in
            if notification.object as? AppState !== state { reset() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in reset() }
        .sheet(item: $selection) { item in
            NavigationStack {
                ScrollView {
                    CatalogLocaleChoices(field: item.field, locale: item.locale) { change in
                        guard selection?.id == item.id else { return }
                        selection = nil
                        save(change, from: item)
                    }
                    .padding(VPSpace.normal)
                }
                .navigationTitle(item.field.title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { selection = nil }.buttonStyle(VPBarButtonStyle(isText: true))
                    }
                }
            }
        }
    }

    private func reset() {
        revision = UUID()
        selection = nil
        local = nil
        connected = false
        profile = nil
        working = false
        failure = nil
    }

    private func loadDevice() async {
        let ticket = revision
        guard !state.isResettingAllData else { return }
        do {
            let settings = state.settingsManager
            let server = try await settings.getBool(key: SettingsKeys.yawfStreamEnabled)
            let guest = try await settings.getBool(key: SettingsKeys.guestModeEnabled)
            guard ticket == revision, !Task.isCancelled else { return }
            connected = server && !guest
            let configured = try await settings.getTMDBApiKey() != nil
            let device = configured ? try await settings.localCatalogLocale() : nil
            guard ticket == revision, !Task.isCancelled else { return }
            local = device
        } catch {
            guard ticket == revision, !Task.isCancelled else { return }
            failure = "Couldn’t read the device’s catalog settings. Your saved preferences haven’t changed."
        }
    }

    private func loadProfile() {
        guard !working, connected, !state.isSwitchingYAWFViewingProfile, !state.isResettingAllData else { return }
        let ticket = revision
        working = true
        failure = nil
        Task {
            defer { if ticket == revision { working = false } }
            do {
                let current = try await state.yawfStreamClient.loadCatalogLocale()
                if ticket == revision { profile = current }
            } catch {
                if ticket == revision { failure = "Couldn’t load the active profile’s catalog settings. Check your YAWF connection." }
            }
        }
    }

    private func save(_ change: CatalogLocale.Change, from item: Selection) {
        guard !working, !state.isResettingAllData, !state.isSwitchingYAWFViewingProfile,
              item.locale.applying(change) != item.locale else { return }
        let ticket = revision
        working = true
        failure = nil
        Task {
            defer { if ticket == revision { working = false } }
            guard ticket == revision else { return }
            do {
                if let original = item.profile {
                    guard profile == original else { return }
                    let updated = try await state.yawfStreamClient.changeCatalogLocale(change, from: original)
                    guard ticket == revision else { return }
                    profile = updated
                } else {
                    guard local == item.locale else { return }
                    let updated = try await state.settingsManager.changeCatalogLocale(change, from: item.locale)
                    guard ticket == revision else { return }
                    local = updated
                }
            } catch {
                guard ticket == revision else { return }
                if item.profile != nil { profile = nil } else { local = nil }
                failure = "Couldn’t confirm the change. Reload settings before trying again."
            }
            // Even a lost reply may mean the server applied the change. Retire
            // offscreen catalog pages too, without signing out the viewer.
            if item.profile != nil {
                state.invalidateYAWFDiscovery()
                if state.searchViewModel.isUsingYAWFCatalog {
                    state.searchDetailSelection = nil
                    state.searchViewModel.invalidateYAWFCatalog()
                }
                NotificationCenter.default.post(name: .yawfCatalogConnectionDidChange, object: state)
            } else {
                NotificationCenter.default.post(name: .metadataProviderDidChange, object: state)
            }
        }
    }
}

struct CatalogLocaleCard: View {
    enum Field {
        case language, region
        var title: String { self == .language ? "Catalog Language" : "Release Region" }
    }

    let title: String
    let locale: CatalogLocale
    let editable: Bool
    var isProfile = false
    let select: (Field) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Label(title, systemImage: "globe").font(VPFont.title2)
            row(.language, value: locale.language.title)
            row(.region, value: locale.region.title)
            Text(isProfile
                ? "These choices apply to the YAWF catalog for this profile. They don’t change viewing restrictions, audio or subtitles."
                : "TMDB uses this language for titles, summaries and episodes. Region selects movie release lists and available content ratings. It doesn’t change viewing restrictions, audio or subtitles.")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(VPSpace.normal)
    }

    @ViewBuilder
    private func row(_ field: Field, value: String) -> some View {
        if editable {
            Button { select(field) } label: {
                HStack(spacing: VPSpace.snug) {
                    details(field, value: value)
                    Image(systemName: "chevron.forward").accessibilityHidden(true)
                }
                .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityLabel(field.title)
            .accessibilityValue(value)
        } else {
            // A profile restriction removes the action, not the information.
            details(field, value: value)
                .font(VPFont.label)
                .accessibilityElement(children: .combine)
        }
    }

    private func details(_ field: Field, value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                Text(field.title).fixedSize()
                Spacer()
                Text(value).foregroundStyle(VPColor.textSecondary).fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(field.title)
                Text(value).foregroundStyle(VPColor.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, VPSpace.snug)
        }
    }
}

struct CatalogLocaleChoices: View {
    let field: CatalogLocaleCard.Field
    let locale: CatalogLocale
    let choose: (CatalogLocale.Change) -> Void

    var body: some View {
        VStack(spacing: VPSpace.snug) {
            switch field {
            case .language:
                ForEach(CatalogLocale.Language.allCases, id: \.self) { language in
                    row(language.title, selected: language == locale.language, change: .language(language))
                }
            case .region:
                ForEach(CatalogLocale.Region.allCases, id: \.self) { region in
                    row(region.title, selected: region == locale.region, change: .region(region))
                }
            }
        }
    }

    private func row(_ title: String, selected: Bool, change: CatalogLocale.Change) -> some View {
        Button { choose(change) } label: {
            HStack {
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
