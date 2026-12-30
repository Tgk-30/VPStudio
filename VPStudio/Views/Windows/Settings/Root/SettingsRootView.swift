import SwiftUI

enum SettingsNavigationInteractionPolicy {
    static func persistedDestinationRawValue(for destination: SettingsDestination) -> String {
        destination.rawValue
    }
}

enum SettingsRootLayoutPolicy {
    static let bottomContentPadding: CGFloat = 120
    static let bottomViewportInset: CGFloat = 72
    static let bottomViewportScrimMaxOpacity: Double = 0.42
}

/// Settings rows: a badge only for something to act on; the recent row's section names what it holds.
enum SettingsBadgePolicy {
    static let recentSectionTitle = "Recently Opened"

    static func showsBadge(_ status: SettingsDestinationStatus) -> Bool {
        status.kind == .warning && !status.message.isEmpty
    }
}

struct SettingsView: View {
    @Environment(\.vpLanguage) private var navText
    @Environment(AppState.self) private var appState
    @Environment(QuickJumpRequest.self) private var quickJump: QuickJumpRequest?

    @Environment(\.browsingExperience) private var experience
    @State private var query = ""
    @State private var didLoadInitialSearch = false
    @State private var isRefreshingStatuses = false
    @State private var statusReadFailed = false
    @State private var destinationStatuses: [SettingsDestination: SettingsDestinationStatus] = [:]
    @State private var statusRefreshTask: Task<[SettingsDestination: SettingsDestinationStatus], Never>?
    @State private var statusRefreshGeneration = 0
    @State private var isShowingResetSheet = false
    @State private var didTriggerQAAutoReset = false
    private let seededRecentDestination: SettingsDestination?
    private let disablesAutomaticTasks: Bool

    @AppStorage(VPDesignFlags.useObsidianGlassKey) private var useObsidianGlass = true
    @AppStorage("settings.last_destination") private var lastDestinationRawValue = ""
    @AppStorage("settings.search_query") private var persistedSearchQuery = ""
    @AppStorage(VPMenuBackgroundIntensityPolicy.appStorageKey)
    private var menuBackgroundIntensityRaw = VPMenuBackgroundIntensityPolicy.defaultValue

    private var filteredGroups: [SettingsDestinationGroup] {
        var groups = experience.groups(matching: query, pinsAppearance: useObsidianGlass, recent: recentDestination)
        if let index = groups.firstIndex(where: { $0.category == .watch }), index != 0 {
            let watching = groups.remove(at: index)
            groups.insert(watching, at: 0)
        }
        guard !offersSimklCleanup else { return groups }
        return groups.compactMap { group in
            let rows = group.destinations.filter { $0 != .simkl }
            return rows.isEmpty ? nil : .init(category: group.category, destinations: rows)
        }
    }

    private var offersSimklCleanup: Bool {
        destinationStatuses[.simkl]?.message == SettingsStatusFormatter.savedSimklSignIn
    }

    private var resultCount: Int {
        let pinned = useObsidianGlass && SettingsDestination.appearance.matches(normalizedQuery)
        let hasShortcut = recentDestination != nil || pinned || SettingsDestination.resetData.matches(normalizedQuery)
        let matchesLanguage = navText.matchesLanguage(query)
        return filteredGroups.flatMap(\.destinations).count + (hasShortcut || matchesLanguage || BrowsingExperience.matches(query) ? 1 : 0)
    }

    private var menuBackgroundIntensity: Binding<Double> {
        Binding(
            get: { SettingsAppearancePolicy.normalizedMenuBackgroundIntensity(menuBackgroundIntensityRaw) },
            set: { menuBackgroundIntensityRaw = SettingsAppearancePolicy.normalizedMenuBackgroundIntensity($0) }
        )
    }

    private var recentDestination: SettingsDestination? {
        guard normalizedQuery.isEmpty,
              let recent = seededRecentDestination ?? SettingsNavigationCatalog.destination(from: lastDestinationRawValue),
              recent != .resetData, recent != .simkl || offersSimklCleanup, experience.allows(recent),
              SettingsAppearancePolicy.showsRecentDestinationShortcut(recent, query: normalizedQuery, pinsAppearance: useObsidianGlass)
        else { return nil }
        return recent
    }

    private var serviceReview: SettingsServiceReview? {
        guard !destinationStatuses.isEmpty else { return nil }
        return SettingsServiceReview(statuses: destinationStatuses, experience: experience)
    }

    private var healthProgress: Double {
        guard let serviceReview else { return 0 }
        return SettingsHealthPolicy.configurationProgress(configured: serviceReview.configured, total: serviceReview.total)
    }

    private var healthTint: Color {
        if healthProgress >= 0.75 { return .green }
        if healthProgress >= 0.45 { return .orange }
        return .yellow
    }

    init(
        initialQuery: String = "",
        initialDidLoadInitialSearch: Bool = false,
        initialIsRefreshingStatuses: Bool = false,
        initialDestinationStatuses: [SettingsDestination: SettingsDestinationStatus] = [:],
        initialIsShowingResetSheet: Bool = false,
        initialRecentDestination: SettingsDestination? = nil,
        disablesAutomaticTasks: Bool = false
    ) {
        _query = State(initialValue: initialQuery)
        _didLoadInitialSearch = State(initialValue: initialDidLoadInitialSearch)
        _isRefreshingStatuses = State(initialValue: initialIsRefreshingStatuses)
        _destinationStatuses = State(initialValue: initialDestinationStatuses)
        _isShowingResetSheet = State(initialValue: initialIsShowingResetSheet)
        self.seededRecentDestination = initialRecentDestination
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    private var legacyBody: some View {
        List {
            if !normalizedQuery.isEmpty { clearSearchButton }
            if BrowsingExperience.matches(query) || navText.matchesLanguage(query) {
                Section {
                    if BrowsingExperience.matches(query) { ExperienceControl() }
                    if navText.matchesLanguage(query) { NavigationLanguageControl() }
                }
            }
            if let resetCleanupWarning = appState.resetCleanupWarning {
                Section("Cleanup Pending") {
                    Label(resetCleanupWarning, systemImage: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                    Button("Retry Secure Cleanup") {
                        Task { await appState.retryCleanup() }
                    }
                }
            }

            if normalizedQuery.isEmpty {
                Section {
                    serviceSetup
                    if let serviceReview {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(serviceReview.progressLabel).font(.caption).foregroundStyle(.secondary)
                            GlassProgressBar(progress: healthProgress, tint: healthTint)
                        }
                    }
                }
            }

            if let recentDestination {
                Section(SettingsBadgePolicy.recentSectionTitle) {
                    destinationLink(for: recentDestination, isRecent: true)
                }
            }

            if SettingsSearchPolicy.shouldShowEmptyState(
                resultCount: resultCount,
                query: query
            ) {
                Section {
                    ContentUnavailableView(
                        "No Matching Settings",
                        systemImage: "magnifyingglass",
                        description: Text(SettingsSearchPolicy.resultsSummary(count: 0, query: query))
                    )
                    .padding(.vertical, 20)
                }

                // A dead end otherwise: offer the near-miss terms so the query can be
                // recovered in one tap instead of retyped.
                let suggestions = SettingsSearchPolicy.suggestions(for: query)
                if !suggestions.isEmpty {
                    Section("Try instead") {
                        ForEach(suggestions, id: \.self) { suggestion in
                            Button {
                                query = suggestion
                            } label: {
                                Label(suggestion, systemImage: "arrow.turn.down.right")
                                    .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                ForEach(filteredGroups) { group in
                    Section {
                        ForEach(group.destinations) { destination in
                            destinationLink(for: destination, isRecent: false)
                        }
                    } header: {
                        SettingsSectionHeader(
                            category: group.category,
                            configuredCount: configuredCountForCategory(group.category),
                            totalCount: group.destinations.count
                        )
                    }
                }
            }

            if SettingsDestination.appearance.matches(normalizedQuery) {
                Section("Appearance") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Menu Background Intensity", systemImage: "circle.lefthalf.filled")
                            Spacer()
                            Text(SettingsAppearancePolicy.menuBackgroundIntensityLabel(for: menuBackgroundIntensity.wrappedValue))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        Slider(value: menuBackgroundIntensity, in: VPMenuBackgroundIntensityPolicy.range)
                            .accessibilityLabel("Menu background intensity")
                            .accessibilityValue(SettingsAppearancePolicy.menuBackgroundIntensityLabel(for: menuBackgroundIntensity.wrappedValue))
                            .accessibilityHint("Adjusts the strength of the cinematic menu background.")
                    }
                    .padding(.vertical, 4)
                }
            }

            if normalizedQuery.isEmpty {
                Section("Quick Actions") {
                    Button {
                        appState.isShowingSetup = true
                    } label: {
                        Label("Run Setup Wizard", systemImage: "wand.and.stars")
                    }

                    Button {
                        Task { await refreshStatuses() }
                    } label: {
                        if isRefreshingStatuses {
                            Label("Refreshing…", systemImage: "arrow.clockwise")
                        } else {
                            Label("Refresh Configuration Status", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isRefreshingStatuses)
                }

                Section("About") {
                    infoRow(title: "Version", value: appVersion)
                    infoRow(title: "Build", value: appBuild)
                    NavigationLink("Open-Source Licences") { OpenSourceLicensesView() }
                        .accessibilityIdentifier("settings.about.licences")
                }
            }

            if SettingsDestination.resetData.matches(normalizedQuery) {
                Section {
                    Button(role: .destructive) {
                        isShowingResetSheet = true
                    } label: {
                        Label("Reset All Data", systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("Permanently erases all settings, credentials, downloads, and local data.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background {
            VPMenuBackground()
                .ignoresSafeArea()
        }
    }

    var body: some View {
        Group {
            if useObsidianGlass {
                obsidianBody
            } else {
                legacyBody
            }
        }
        // Search needs the system bar either way. Name the page there rather
        // than under it, where a second heading pushed the settings down.
        .modifier(VPNavigationTitleModifier(title: navText.title(.settings)))
        .sheet(isPresented: $isShowingResetSheet) {
            ResetDataView()
        }
        .navigationDestination(for: PlaybackSettingsRoute.self) { route in
            route.destination
                .modifier(VPNavigationTitleModifier(title: "", replacesBackButton: true))
                .onAppear { lastDestinationRawValue = SettingsNavigationInteractionPolicy.persistedDestinationRawValue(for: .player) }
        }
        .navigationDestination(for: SettingsDestination.self) { destination in
            if experience.allows(destination) {
                destinationView(for: destination)
                    .modifier(VPNavigationTitleModifier(title: "", replacesBackButton: true))
                    .onAppear {
                        lastDestinationRawValue = SettingsNavigationInteractionPolicy.persistedDestinationRawValue(
                            for: destination
                        )
                    }
            } else {
                ExperienceControl().padding(VPSpace.normal)
            }
        }
        .searchable(text: $query, prompt: "Search settings")
        .toolbar {
            if let quickJump {
                ToolbarItem(placement: .primaryAction) {
                    Button(navText.quickJump, systemImage: "command", action: quickJump.open).buttonStyle(VPBarButtonStyle(isText: true))
                        .labelStyle(.titleAndIcon)
                        .help("\(navText.quickJump) (⌘K)")
                }
            }
        }
        .task {
            guard !disablesAutomaticTasks else {
                didLoadInitialSearch = true
                return
            }
            if !didLoadInitialSearch {
                query = persistedSearchQuery
                didLoadInitialSearch = true
            }
            await appState.refreshPendingRemovals()
            await refreshStatuses()
            if QARuntimeOptions.autoOpenResetSheet, !didTriggerQAAutoReset {
                didTriggerQAAutoReset = true
                isShowingResetSheet = true
            }
        }
        .refreshable {
            await refreshStatuses()
        }
        .onChange(of: experience) { _, _ in
            guard !disablesAutomaticTasks else { return }
            retireServiceStatuses()
            Task { await refreshStatuses() }
        }
        .onChange(of: query) { _, newValue in
            persistedSearchQuery = newValue
        }
        .onChange(of: offersSimklCleanup, initial: true) { _, offered in
            quickJump?.offersSimklCleanup = offered
        }
        .onDisappear {
            quickJump?.offersSimklCleanup = false
            statusRefreshGeneration &+= 1
            statusRefreshTask?.cancel()
            statusRefreshTask = nil
            isRefreshingStatuses = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .metadataApiKeyDidChange)) { _ in
            Task { await refreshStatuses() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .indexersDidChange)) { _ in
            Task { await refreshStatuses() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange)) { _ in
            Task { await refreshStatuses() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .localModelsDidChange)) { _ in
            Task { await refreshStatuses() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSubtitlesDidChange)) { _ in
            Task { await refreshStatuses() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .settingsDidChange)) { _ in
            Task { await refreshStatuses() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appDidResetAllData)) { _ in
            query = ""
            persistedSearchQuery = ""
            lastDestinationRawValue = ""
            didLoadInitialSearch = false
            isShowingResetSheet = false
            retireServiceStatuses()
            Task { await refreshStatuses() }
        }
    }

    // MARK: - Obsidian Glass body

    private var obsidianBody: some View {
        VPPageShell(
            title: "",
            bottomContentPadding: SettingsRootLayoutPolicy.bottomContentPadding,
            bottomViewportInset: SettingsRootLayoutPolicy.bottomViewportInset,
            bottomViewportScrimMaxOpacity: SettingsRootLayoutPolicy.bottomViewportScrimMaxOpacity,
            suppressesBackgroundMaterial: true
        ) {
            if normalizedQuery.isEmpty { serviceSetup } else { clearSearchButton }
            if BrowsingExperience.matches(query) { ExperienceControl().glassSurface(.raised) }
            // In the same material as the cards around it (journey J6).
            if navText.matchesLanguage(query) { NavigationLanguageControl().glassSurface(.raised) }

            if SettingsDestination.appearance.matches(normalizedQuery) {
                // The section cards' own padding, so its icon and title share their columns.
                obsidianDestinationLink(.appearance, isRecent: false)
                    .padding(VPSpace.tight)
                    .glassSurface(.raised)
            }

            if let resetCleanupWarning = appState.resetCleanupWarning {
                VPCard(elevation: .raised) {
                    VStack(alignment: .leading, spacing: VPSpace.snug) {
                        Label("Cleanup Pending", systemImage: "exclamationmark.shield.fill")
                            .font(VPFont.title2)
                            .foregroundStyle(VPColor.warning)
                        Text(resetCleanupWarning)
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                        Button("Retry Secure Cleanup") {
                            Task { await appState.retryCleanup() }
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            }

            if let recentDestination {
                obsidianSection(SettingsBadgePolicy.recentSectionTitle, icon: "clock.arrow.circlepath") {
                    obsidianDestinationLink(recentDestination, isRecent: true)
                }
            }

            if SettingsSearchPolicy.shouldShowEmptyState(
                resultCount: resultCount,
                query: query
            ) {
                VPStateCard(
                    systemImage: "magnifyingglass",
                    title: "No Matching Settings",
                    message: SettingsSearchPolicy.resultsSummary(count: 0, query: query)
                )
                .frame(maxWidth: .infinity)
            } else {
                ForEach(filteredGroups) { group in
                    obsidianSection(
                        group.category.title,
                        icon: categoryIcon(group.category)
                    ) {
                        ForEach(Array(group.destinations.enumerated()), id: \.element.id) { index, destination in
                            obsidianDestinationLink(destination, isRecent: false)
                            if index < group.destinations.count - 1 {
                                Divider().overlay(VPColor.specularDim).padding(.leading, 72)
                            }
                        }
                        // One About (journey J6): Privacy & Data with the version, build and licences.
                        if group.category == .about && normalizedQuery.isEmpty {
                            Divider().overlay(VPColor.specularDim).padding(.leading, VPSpace.normal)
                            aboutRows
                        }
                    }
                }
            }

            if normalizedQuery.isEmpty {
                if !filteredGroups.contains(where: { $0.category == .about }) {
                    obsidianSection(SettingsCategory.about.title, icon: "info.circle") { aboutRows }
                }
                // Run Setup is the top card's (journey J6); this keeps the status refresh.
                obsidianSection("Status", icon: "arrow.clockwise") {
                    Button { Task { await refreshStatuses() } } label: {
                        Label(isRefreshingStatuses ? "Refreshing…" : "Refresh Status",
                              systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(isRefreshingStatuses)
                    .padding(VPSpace.snug)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // Test Mode only for Advanced, under its own heading at the bottom (journey J6).
            if experience == .advanced, SettingsNavigationCatalog.orderedDestinations.contains(.testMode),
               SettingsDestination.testMode.matches(normalizedQuery) {
                obsidianSection("Developer", icon: "hammer") {
                    obsidianDestinationLink(.testMode, isRecent: false)
                }
            }

            if SettingsDestination.resetData.matches(normalizedQuery) {
                VPCard(elevation: .raised) {
                    VStack(alignment: .leading, spacing: VPSpace.snug) {
                        Button { isShowingResetSheet = true } label: {
                            Label("Reset All Data", systemImage: "trash")
                        }
                        .buttonStyle(VPButtonStyle(kind: .destructive))

                        Text("Permanently erases all settings, credentials, downloads, and local data.")
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textTertiary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var aboutRows: some View {
        obsidianAboutRow("Version", appVersion)
        Divider().overlay(VPColor.specularDim).padding(.leading, VPSpace.normal)
        obsidianAboutRow("Build", appBuild)
        Divider().overlay(VPColor.specularDim).padding(.leading, VPSpace.normal)
        NavigationLink {
            OpenSourceLicensesView()
        } label: {
            HStack {
                Text("Open-Source Licences").font(VPFont.body).foregroundStyle(VPColor.textPrimary)
                Spacer()
                Image(systemName: "chevron.forward").foregroundStyle(VPColor.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, VPSpace.normal)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.about.licences")
    }

    private var clearSearchButton: some View {
        Button("Show All Settings", systemImage: "xmark.circle") { query = "" }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("settings.clearSearch")
    }

    private var serviceSetup: some View {
        SettingsServiceSetupCard(review: serviceReview, failed: statusReadFailed,
            onSetup: { appState.isShowingSetup = true },
            onRetry: { Task { await refreshStatuses() } })
            .padding(.vertical, VPSpace.snug)
            .glassSurface(.raised)
    }

    @ViewBuilder
    private var obsidianAppearanceCardContent: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            HStack {
                Label("Menu Background Intensity", systemImage: "circle.lefthalf.filled")
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textPrimary)
                Spacer()
                Text(SettingsAppearancePolicy.menuBackgroundIntensityLabel(for: menuBackgroundIntensity.wrappedValue))
                    .font(VPFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(VPColor.textSecondary)
            }
            Slider(value: menuBackgroundIntensity, in: VPMenuBackgroundIntensityPolicy.range)
                .tint(VPColor.accent)
                .accessibilityLabel("Menu background intensity")
                .accessibilityValue(SettingsAppearancePolicy.menuBackgroundIntensityLabel(for: menuBackgroundIntensity.wrappedValue))
                .accessibilityHint("Adjusts the strength of the cinematic menu background.")
        }
        .padding(VPSpace.snug)
    }

    @ViewBuilder
    private func obsidianSection<Content: View>(
        _ title: String,
        icon: String,
        badge: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            // The heading's glyph is centred in the rows' icon column and its text starts in
            // their text column, so the page reads as two columns from top to bottom.
            HStack(spacing: VPRowMetrics.iconSpacing) {
                VPSectionBadge(systemImage: icon, width: VPRowMetrics.iconSide)
                VPSectionHeader(title: title)
                if let badge {
                    VPBadge(text: badge)
                        .accessibilityLabel(badge)
                }
            }
            .padding(.leading, VPSpace.tight + VPRowMetrics.horizontalPadding)
            VPCard(padding: VPSpace.tight) {
                VStack(spacing: 0) { content() }
            }
        }
    }

    @ViewBuilder
    private func playbackResult(_ route: PlaybackSettingsRoute) -> some View {
        NavigationLink(value: route) {
            VPRow(route.title, subtitle: route.hint, systemImage: route.symbol) {
                Image(systemName: "chevron.forward").accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.playback.result")
    }

    @ViewBuilder
    private func obsidianDestinationLink(_ destination: SettingsDestination, isRecent: Bool) -> some View {
        if destination == .player, let match = PlaybackSettingsRoute.match(query) {
            playbackResult(match)
        } else {
            NavigationLink(value: destination) {
                VPRow(destination.title, subtitle: destination.summary, systemImage: destination.icon, iconTint: destination.tintColor) {
                    HStack(spacing: VPSpace.tight) {
                        // The section already says it was opened recently; a status
                        // shows only when it asks the viewer to do something (E4).
                        if let status = destinationStatuses[destination], SettingsBadgePolicy.showsBadge(status) {
                            GlassTag(text: status.message, tintColor: statusColor(status.kind))
                                .accessibilityHidden(true) // status conveyed via the row's hint
                        }
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VPColor.textTertiary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(destinationStatuses[destination]?.message ?? "")
        }
    }

    private func obsidianAboutRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(VPFont.body).foregroundStyle(VPColor.textPrimary)
            Spacer()
            Text(value).font(VPFont.body).monospacedDigit().foregroundStyle(VPColor.textSecondary)
        }
        .padding(.horizontal, VPSpace.normal)
        .frame(minHeight: 52)
    }

    private func statusColor(_ kind: SettingsStatusKind) -> Color {
        switch kind {
        case .positive: return VPColor.success
        case .warning:  return VPColor.warning
        // textSecondary, not tertiary: neutral pills sit at the darkened bottom
        // edge of the scrolled window where tertiary luminance stops reading.
        case .neutral:  return VPColor.textSecondary
        }
    }

    private func categoryIcon(_ category: SettingsCategory) -> String {
        switch category {
        case .connect:  return "link"
        case .watch:    return "play.rectangle"
        case .discover: return "safari"
        case .library:  return "books.vertical"
        case .about:    return "info.circle"
        }
    }

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    private var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    @ViewBuilder
    private func destinationView(for destination: SettingsDestination) -> some View {
        switch destination {
        case .debrid:
            DebridSettingsView()
        case .debridCloud:
            DebridCloudView()
        case .yawfStream:
            YAWFStreamSettingsView()
        case .indexers:
            IndexerSettingsView()
        case .metadata:
            MetadataSettingsView()
        case .ai:
            AISettingsView()
        case .trakt:
            TraktSettingsView()
        case .simkl:
            SimklSettingsView()
        case .imdbImport:
            IMDbImportSettingsView()
        case .player:
            PlayerSettingsView()
        case .subtitles:
            SubtitleSettingsView()
        case .appearance:
            AppearanceSettingsView()
        case .environments:
            EnvironmentSettingsView()
        case .library:
            LibraryView(isSettingsDestination: true)
        case .downloads:
            DownloadsView()
        case .privacy:
            PrivacyModeSettingsView()
        case .resetData:
            ResetDataView()
        case .testMode:
            // Unreachable in Release: `SettingsNavigationCatalog` filters `.testMode` out of
            // the list and refuses it from a restored raw value. Compiling the body out is
            // belt-and-braces so no future navigation path can render it by accident.
            // (TestModeView.swift itself still compiles in Release — it also holds
            // `TestScreenLaunchPolicy`, which ContentView uses — so this drops the call
            // site, not necessarily the type.)
            #if DEBUG
            TestModeView()
            #else
            EmptyView()
            #endif
        }
    }

    @ViewBuilder
    private func destinationLink(for destination: SettingsDestination, isRecent: Bool) -> some View {
        if destination == .player, let match = PlaybackSettingsRoute.match(query) {
            playbackResult(match)
        } else {
            NavigationLink(value: destination) {
                SettingsDestinationRow(
                    destination: destination,
                    status: destinationStatuses[destination],
                    isRecent: isRecent
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func configuredCountForCategory(_ category: SettingsCategory) -> Int {
        filteredGroups.filter { $0.category == category }.flatMap(\.destinations)
            .filter { destination in
                destinationStatuses[destination]?.kind == .positive
            }
            .count
    }

    private func infoRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
        }
    }

    // Invalidate synchronously. A result for the previous experience may
    // already be queued when the replacement task is scheduled.
    @MainActor
    private func retireServiceStatuses() {
        statusRefreshGeneration &+= 1
        statusRefreshTask?.cancel()
        statusRefreshTask = nil
        destinationStatuses = [:]
        statusReadFailed = false
        isRefreshingStatuses = false
    }

    @MainActor
    private func refreshStatuses() async {
        guard !disablesAutomaticTasks, !Task.isCancelled else { return }
        statusRefreshGeneration &+= 1
        let generation = statusRefreshGeneration
        statusRefreshTask?.cancel()
        isRefreshingStatuses = true
        statusReadFailed = false
        let refreshTask: Task<[SettingsDestination: SettingsDestinationStatus], Never> = Task { @MainActor in
            guard let snapshot = try? await captureStatusSnapshot(), !Task.isCancelled else {
                return [SettingsDestination: SettingsDestinationStatus]()
            }
            return SettingsServiceReview.statuses(snapshot, experience: experience)
        }
        statusRefreshTask = refreshTask
        let nextStatuses = await withTaskCancellationHandler(
            operation: { await refreshTask.value },
            onCancel: { refreshTask.cancel() }
        )
        guard !Task.isCancelled, statusRefreshGeneration == generation else { return }
        destinationStatuses = nextStatuses
        statusReadFailed = nextStatuses.isEmpty
        statusRefreshTask = nil
        isRefreshingStatuses = false
    }

    private func captureStatusSnapshot() async throws -> SettingsStatusSnapshot {
        try await SettingsStatusReader.read(in: appState, experience: experience, includingDetails: true)
    }
}
