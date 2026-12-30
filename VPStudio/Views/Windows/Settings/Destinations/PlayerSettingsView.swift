import SwiftUI

// MARK: - Player Settings

struct PlayerSettingsView: View {
    @Environment(\.browsingExperience) private var experience
    private enum LoadState { case checking, ready, unavailable }
    private enum SourceLimitRecovery { case retry, discard }

    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var page: PlaybackSettingsPage
    @State private var preferredQuality: VideoQuality = .hd1080p
    @State private var autoPlay = true
    @State private var startDefaults = PlaybackStartDefaults()
    @State private var failedStartSave = false
    @State private var hardwareDecoding = true
    #if os(visionOS)
    @AppStorage(PlayerDeinterlacingMode.preferenceKey) private var deinterlacing = PlayerDeinterlacingMode.auto
    @AppStorage(DisplayRateWish.preferenceKey) private var displayFollowsFilm = false
    #endif
    @State private var playerEngineStrategy: PlayerEngineStrategy = .compatibility
    @State private var playbackModePreference = PlayerPlaybackModePreference()
    @State private var externalPlayerApp: ExternalPlayerApp = .builtIn
    @State private var externalPlayerTemplate = ""
    @State private var preferCached = true
    @State private var instantStreamsOnly = false
    @State private var preferAtmos = true
    @State private var hdrPreference: HDRPreference = .auto
    @State private var sourceFilterPreset: SourceFilterPreset = .balanced
    @State private var sourceFilterHideDownloads = false
    @State private var sourceFilterHideCam = true
    @State private var sourceFilterMinimumSeeders = 0
    @State private var sourceFilterMaximumSizeGB: Double = 0
    @State private var sourceFilterMinimumQuality: VideoQuality = .unknown
    @State private var dataSaverEnabled = false
    @State private var sourceFilterMaximumQuality: VideoQuality = .unknown
    @State private var loadState: LoadState = .checking
    @State private var submittedSourceFilters: SourceFilterOptions?
    @State private var failedSourceFilterRevision: UInt64?
    @State private var persistenceTask: Task<Void, Never>?
    @State private var runtimeDiagnosticsEnabled = false
    @State private var guestModeEnabled = false
    @State private var navigationLayout: NavigationLayout = .bottomTabBar
    @State private var surfaceError: AppError?
    private let disablesAutomaticTasks: Bool
    private let sourceLimitsOnly: Bool

    init(
        initialPreferredQuality: VideoQuality = .hd1080p,
        initialAutoPlay: Bool = true,
        initialHardwareDecoding: Bool = true,
        initialPlayerEngineStrategy: PlayerEngineStrategy = .compatibility,
        initialPlayerPlaybackMode: PlayerPlaybackMode = .ksPlayerDirect,
        initialExternalPlayerApp: ExternalPlayerApp = .builtIn,
        initialExternalPlayerTemplate: String = "",
        initialPreferCached: Bool = true,
        initialInstantStreamsOnly: Bool = false,
        initialPreferAtmos: Bool = true,
        initialHDRPreference: HDRPreference = .auto,
        initialRuntimeDiagnosticsEnabled: Bool = false,
        initialNavigationLayout: NavigationLayout = .bottomTabBar,
        initialSurfaceError: AppError? = nil,
        disablesAutomaticTasks: Bool = false,
        sourceLimitsOnly: Bool = false,
        initialPage: PlaybackSettingsPage = .watching
    ) {
        _page = State(initialValue: initialPage)
        _preferredQuality = State(initialValue: initialPreferredQuality)
        _autoPlay = State(initialValue: initialAutoPlay)
        _hardwareDecoding = State(initialValue: initialHardwareDecoding)
        _playerEngineStrategy = State(initialValue: initialPlayerEngineStrategy)
        _playbackModePreference = State(initialValue: PlayerPlaybackModePreference(
            initialMode: disablesAutomaticTasks ? initialPlayerPlaybackMode : nil))
        _externalPlayerApp = State(initialValue: initialExternalPlayerApp)
        _externalPlayerTemplate = State(initialValue: initialExternalPlayerTemplate)
        _preferCached = State(initialValue: initialPreferCached)
        _instantStreamsOnly = State(initialValue: initialInstantStreamsOnly)
        _preferAtmos = State(initialValue: initialPreferAtmos)
        _hdrPreference = State(initialValue: initialHDRPreference)
        _runtimeDiagnosticsEnabled = State(initialValue: initialRuntimeDiagnosticsEnabled)
        _navigationLayout = State(initialValue: initialNavigationLayout)
        _surfaceError = State(initialValue: initialSurfaceError)
        self.disablesAutomaticTasks = disablesAutomaticTasks
        self.sourceLimitsOnly = sourceLimitsOnly
    }

    var body: some View {
        formContent
    }

    private var formContent: some View {
        VPPageShell(title: "", suppressesBackgroundMaterial: true) {
            if let surfaceError {
                SettingsErrorBanner(error: surfaceError)
            }

            if !sourceLimitsOnly {
                PlaybackSettingsPicker(selection: $page)
                if page == .watching {
                    #if os(visionOS)
                    engineSection
                    #else
                    if canEditSettings { engineSection }
                    #endif
                    playerLinks
                }
            }
            if canEditSettings {
                if sourceLimitsOnly {
                    bandwidthSection
                    sourceFiltersSection
                } else {
                    // A late failure cannot disappear when the viewer changes pages.
                    if page != .streams, let revision = failedSourceFilterRevision {
                        PlayerSourceLimitsSaveRecovery(onRetry: { recoverSourceLimits(revision, action: .retry) },
                            onUseSaved: { recoverSourceLimits(revision, action: .discard) })
                    }
                    switch page {
                    case .watching:
                        playbackSection
                    case .streams:
                        qualitySection
                        bandwidthSection
                        if experience == .advanced {
                            sourceFiltersSection
                        } else {
                            ExperienceControl().glassSurface(.raised)
                        }
                    case .picture:
                        highFidelitySection
                        #if os(visionOS)
                        videoProcessingSection
                        #endif
                        VPCard { PlayerStartVolumeSetting() }
                        languagesLink
                    case .more:
                        playerAppSection
                        privacySection
                        navigationSection
                        diagnosticsSection
                    }
                }
            } else {
                PlayerSettingsLoadStatus(failed: loadState == .unavailable,
                    onRetry: { retrySettings() },
                    onRetrySourceSave: failedSourceFilterRevision.map { revision in
                        { recoverSourceLimits(revision, action: .retry) }
                    },
                    onUseSavedSourceLimits: failedSourceFilterRevision.map { revision in
                        { recoverSourceLimits(revision, action: .discard) }
                    })
            }
        }
        // The page's title sits on the bar beside Back, as on Trending Now (batch 5 item 4):
        // no empty band between the back button and an in-page heading.
        .modifier(VPNavigationTitleModifier(title: sourceLimitsOnly ? "Source Limits" : "Playback"))
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            guard !disablesAutomaticTasks else { return }
            if !sourceLimitsOnly { await loadPlaybackMode() }
            await loadSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerPlaybackModeDidChange)) { notification in
            guard !disablesAutomaticTasks, !sourceLimitsOnly,
                  (notification.object as? SettingsManager) === appState.settingsManager else { return }
            playbackModePreference.invalidate()
            Task { await loadPlaybackMode() }
        }
    }

    /// Section scaffold: a glass card with a tracked header, replacing the stock `Form` `Section`.
    /// Kept as a small generic helper so each section body stays under the Swift type-check budget.
    @ViewBuilder
    private func sectionCard<Content: View>(
        _ title: String,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: title)
                content()
            }
        }
    }

    private var canEditSettings: Bool {
        loadState == .ready || disablesAutomaticTasks
    }

    /// Loading assigns state directly. Only an input through the control
    /// binding can write a setting or update the running app's mirrors.
    private func editing<Value: Equatable>(_ value: Binding<Value>, onEdit: @escaping (Value) -> Void) -> Binding<Value> {
        Binding(get: { value.wrappedValue }, set: { newValue in
            guard canEditSettings, newValue != value.wrappedValue else { return }
            value.wrappedValue = newValue
            onEdit(newValue)
        })
    }

    private func labeledSetting<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(spacing: VPSpace.normal))
        return layout {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
            if !stacked { Spacer(minLength: VPSpace.tight) }
            content()
        }
    }

    private var playerLinks: some View {
        VPCard(padding: VPSpace.normal) {
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize {
                    HStack(spacing: VPSpace.roomy) {
                        controlsLink.frame(minWidth: 320)
                        Divider()
                        languagesLink.frame(minWidth: 320)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: VPSpace.snug) {
                    controlsLink
                    Divider()
                    languagesLink
                }
            }
        }
    }

    private var controlsLink: some View {
        NavigationLink {
            PlayerCustomizationView()
                .modifier(VPNavigationTitleModifier(title: "Player Customization", replacesBackButton: true))
        } label: {
            shortcut("Player Controls", icon: "slider.horizontal.3", detail: "Dock, size, seeking and shortcuts")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.playback.controls")
    }

    private var languagesLink: some View {
        NavigationLink {
            SubtitleSettingsView()
                .modifier(VPNavigationTitleModifier(replacesBackButton: true))
        } label: {
            shortcut("Audio & Subtitles", icon: "captions.bubble", detail: "Languages, caption style and timing")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.playback.languages")
    }

    private func shortcut(_ title: String, icon: String, detail: String) -> some View {
        HStack(spacing: VPSpace.normal) {
            Image(systemName: icon).font(.title2).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(title).font(VPFont.rowTitle)
                Text(detail).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
        .contentShape(Rectangle())
    }

    private var navigationSection: some View {
        sectionCard("Navigation") {
            labeledSetting("Layout") {
                VPPicker("Layout", selection: editing($navigationLayout, onEdit: saveNavigationLayout)) {
                    ForEach(NavigationLayout.allCases, id: \.self) { layout in
                        Text(layout.displayName).tag(layout)
                    }
                }
                .labelsHidden()
            }

            NavigationLink("Labels, order, visibility & start screen") { NavigationSettingsView() }
                .accessibilityIdentifier("player.navigation.customize")

            Text("Show tabs below the window or in a sidebar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var qualitySection: some View {
        sectionCard("Stream Preferences") {
            labeledSetting("Preferred Quality") {
                VPPicker("Preferred Quality", selection: editing($preferredQuality, onEdit: savePreferredQuality)) {
                    Text("4K").tag(VideoQuality.uhd4k)
                    Text("1080p").tag(VideoQuality.hd1080p)
                    Text("720p").tag(VideoQuality.hd720p)
                }
                .labelsHidden()
            }
            Text(experience == .advanced ? "Try this resolution first when it’s ready. Set a cap with Maximum Quality." : "Try this resolution first when it’s ready. Switch to Advanced to set a maximum.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            instantStreamsControl
            if !instantStreamsOnly {
                Toggle("Instant Streams First", isOn: editing($preferCached, onEdit: savePreferCached))
                Text("List ready streams above higher-quality downloads.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var instantStreamsControl: some View {
        Toggle("Instant Streams Only", isOn: editing($instantStreamsOnly) { _ in persistSourceFilters() })
            .accessibilityIdentifier("settings.streams.instantOnly")
        Text("Start with direct links and confirmed cached copies. Choose All Versions to see other copies for one search.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var playbackSection: some View {
        VPCard {
          VStack(alignment: .leading, spacing: VPSpace.normal) {
            if failedStartSave {
                Label("A playback default couldn’t be saved.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(VPColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Reload Saved Defaults") { Task { await loadSettings() } }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
            PlayerStartSpeed(selection: editing($startDefaults.speed) {
                persist(.string(key: SettingsKeys.defaultPlaybackSpeed, value: String($0)), isStartDefault: true)
            })
            .buttonStyle(.plain)
            .disabled(failedStartSave)
            Divider()
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize {
                    HStack(alignment: .top, spacing: VPSpace.roomy) {
                        subtitleStartControl.frame(minWidth: 240, idealWidth: 250, maxWidth: .infinity)
                        Divider()
                        memoryControl.frame(minWidth: 250, idealWidth: 260, maxWidth: .infinity)
                        Divider()
                        nextEpisodeControl.frame(minWidth: 260, idealWidth: 275, maxWidth: .infinity)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    subtitleStartControl
                    Divider()
                    memoryControl
                    Divider()
                    nextEpisodeControl
                }
            }
            if autoPlay && dataSaverEnabled {
                Button("Review Data Saver", systemImage: "speedometer") { page = .streams }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
          }
        }
    }

    private var subtitleStartControl: some View {
        let off = editing($startDefaults.subtitlesOff) {
            persist(.bool(key: SettingsKeys.startSubtitlesOff, value: $0), isStartDefault: true)
        }
        return VStack(alignment: .leading, spacing: VPSpace.tight) {
            Toggle("Show Subtitles", isOn: Binding(get: { !off.wrappedValue }, set: { off.wrappedValue = !$0 }))
            .disabled(failedStartSave)
            .accessibilityIdentifier("settings.playback.showSubtitles")
            Text(startDefaults.subtitlesOff ? "Start with captions off." : "Use preferred languages when available.")
                .font(.callout).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var memoryControl: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Toggle("Remember Choices", isOn: editing($startDefaults.rememberChoices) {
                persist(.bool(key: SettingsKeys.rememberTitleChoices, value: $0), isStartDefault: true)
            })
            .disabled(failedStartSave)
            .accessibilityIdentifier("settings.playback.rememberChoices")
            Text(startDefaults.rememberChoices
                 ? "Saved audio, subtitles and speed take priority for each title."
                 : "Use defaults without erasing saved choices.")
                .font(.callout).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var nextEpisodeControl: some View {
        PlayerEpisodeAdvanceSettings(autoPlayNext: editing($autoPlay, onEdit: saveAutoPlay),
                                     dataSaverEnabled: dataSaverEnabled)
    }

    private var engineSection: some View {
        sectionCard("Default Player") {
            if canEditSettings, externalPlayerApp != .builtIn {
                Button { page = .more } label: {
                    shortcut("New streams may open in \(externalPlayerApp.displayName)", icon: "arrow.up.forward.app",
                             detail: "Change the app in Apps & Privacy. The choice below applies inside VPStudio.")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.playback.changeApp")
            }
            #if os(visionOS)
            PlayerPlaybackEngineSettingsContent(preference: playbackModePreference,
                onReload: { Task { await loadPlaybackMode() } }, onSelect: savePlaybackMode)
            if playbackModePreference.mode == .apple {
                PlayerWindowFallbackSetting()
            }
            #else
            labeledSetting("Player Engine Mode") {
                VPPicker("Player Engine Mode", selection: editing($playerEngineStrategy, onEdit: savePlayerEngineStrategy)) {
                    ForEach(PlayerEngineStrategy.allCases) { strategy in
                        Text(strategy.displayName).tag(strategy)
                    }
                }
                .labelsHidden()
            }

            Text(playerEngineStrategy.summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Tip: Compatibility is the safest. Adaptive is best when you want automatic fallback between engines.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            #endif
        }
    }

    @ViewBuilder
    private var playerAppSection: some View {
        sectionCard("Player App") {
            labeledSetting("Open New Streams With") {
                VPPicker("Open New Streams With", selection: editing($externalPlayerApp, onEdit: saveExternalPlayerApp)) {
                    ForEach(ExternalPlayerApp.allCases) { app in
                        Text(app.displayName).tag(app)
                    }
                }
                .labelsHidden()
            }

            if externalPlayerApp == .custom {
                TextField(
                    "Custom URL Template",
                    text: editing($externalPlayerTemplate, onEdit: saveExternalPlayerTemplate),
                    prompt: Text("player://open?url={url}")
                )

                switch ExternalPlayerRouting.validationResult(forCustomTemplate: externalPlayerTemplate) {
                case .empty:
                    EmptyView()
                case .valid:
                    Text("Use {url} for the stream URL. VPStudio percent-encodes it before launch.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .invalid(let message):
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Text(externalPlayerApp.summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            if externalPlayerApp != .builtIn {
                Text("Resume, downloads, and streams that require app access stay in VPStudio so your place and stream access are preserved. If the system can’t open the selected app, VPStudio plays the stream here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var highFidelitySection: some View {
        sectionCard("Picture & Sound") {
            Toggle(isOn: editing($preferAtmos, onEdit: savePreferAtmos)) {
                Text("Prefer Dolby Atmos, Dolby TrueHD and DTS-HD")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: VPSpace.minTapTarget)
            }

            labeledSetting("Preferred HDR") {
                VPPicker("Preferred HDR", selection: editing($hdrPreference, onEdit: saveHDRPreference)) {
                    ForEach(HDRPreference.allCases, id: \.self) { preference in
                        Text(preference.fileTagPreference).tag(preference)
                    }
                }
                .labelsHidden()
            }

            Text("These preferences rank eligible sources. They don’t change the picture or audio of a video that’s already open.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            #if !os(visionOS)
            Toggle("Hardware Decoding", isOn: editing($hardwareDecoding, onEdit: saveHardwareDecoding))
            #endif
        }
    }

    #if os(visionOS)
    private var videoProcessingSection: some View {
        sectionCard("VPStudio Player") {
            Toggle(isOn: editing($hardwareDecoding, onEdit: saveHardwareDecoding)) {
                Text("Hardware Decoding").frame(minHeight: VPSpace.minTapTarget)
            }
                .accessibilityLabel("VPStudio Player Hardware Decoding")
            labeledSetting("Deinterlacing") {
                PlayerDeinterlacingChoice(selection: $deinterlacing)
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.large)
            }
            Text("Applies the next time you open a video in VPStudio Player. Apple's player manages its own decoder.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $displayFollowsFilm) {
                Text("Match Display to Film (Trial)")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            Text("A trial: asks the display to follow films of 24 pictures a second. The headset may ignore it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    #endif

    private var sourceFiltersSection: some View {
        sectionCard("Source Filters") {
            labeledSetting("Filter Preset") {
                VPPicker("Filter Preset", selection: sourceFilterPresetBinding) {
                    ForEach(SourceFilterPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .labelsHidden()
            }

            Text(sourceFilterPreset.summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            if sourceFilterPreset == .custom {
                if !instantStreamsOnly {
                    Toggle("Hide Confirmed Downloads", isOn: editing($sourceFilterHideDownloads) { _ in persistSourceFilters() })
                }
                Toggle("Hide CAM Sources", isOn: editing($sourceFilterHideCam) { _ in persistSourceFilters() })

                Stepper(
                    "Minimum Seeders: \(sourceFilterMinimumSeeders)",
                    value: editing($sourceFilterMinimumSeeders) { _ in persistSourceFilters() },
                    in: 0...500,
                    step: 5
                )

                labeledSetting("Minimum Quality") {
                    VPPicker("Minimum Quality", selection: editing($sourceFilterMinimumQuality) { _ in persistSourceFilters() }) {
                        Text("Any").tag(VideoQuality.unknown)
                        Text("720p").tag(VideoQuality.hd720p)
                        Text("1080p").tag(VideoQuality.hd1080p)
                        Text("4K").tag(VideoQuality.uhd4k)
                    }
                    .labelsHidden()
                }
            }
        }
    }

    private var bandwidthSection: some View {
        sectionCard("Data & Limits") {
            if sourceLimitsOnly { instantStreamsControl }
            Toggle("Data Saver", isOn: editing($dataSaverEnabled) { _ in persistSourceFilters() })
            Text("Hides streams known to exceed 720p or 5 GB and pauses between streaming episodes. Stricter limits still apply.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #if os(visionOS)
            if let limit = PlayerStreamingQuality.Item.resolution(for: currentSourceFilterOptions.effectiveMaximumQuality) {
                Text("On adaptive streams, Apple's player requests up to \(Int(limit.height))p. Fixed files aren’t re-encoded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #endif

            if sourceLimitsOnly || experience == .advanced {
                labeledSetting("Maximum Quality") {
                    VPPicker("Maximum Quality", selection: editing($sourceFilterMaximumQuality) { _ in persistSourceFilters() }) {
                        Text("Any").tag(VideoQuality.unknown)
                        ForEach(VideoQuality.allCases.filter { $0 != .unknown }.sorted(), id: \.self) { quality in
                            Text(quality.rawValue).tag(quality)
                        }
                    }
                    .labelsHidden()
                }

                labeledSetting("Maximum File Size") {
                    Menu {
                        ForEach([0.0, 2.5, 5, 10, 15, 25, 50, 100, 250, 500], id: \.self) { size in
                            Button(size <= 0 ? "Unlimited" : "\(SourceFilterOptions.formatGB(size)) GB") {
                                selectMaximumSourceSize(size)
                            }
                        }
                    } label: {
                        Label(sourceFilterMaximumSizeGB <= 0 ? "Unlimited" : "\(SourceFilterOptions.formatGB(sourceFilterMaximumSizeGB)) GB",
                              systemImage: "chevron.up.chevron.down")
                    }
                    .accessibilityLabel("Maximum file size")
                }
                Stepper("Adjust by 0.5 GB", value: Binding(get: { sourceFilterMaximumSizeGB }, set: {
                    selectMaximumSourceSize($0)
                }), in: 0...SourceFilterOptions.maximumSizeLimitGB, step: 0.5)
                    .accessibilityLabel("Maximum source size")
                    .accessibilityValue(sourceFilterMaximumSizeGB <= 0 ? "Unlimited" : "\(SourceFilterOptions.formatGB(sourceFilterMaximumSizeGB)) gigabytes")

                Text("Changing file size customizes the source preset. These limits don’t cap network speed. Versions with unknown quality or size can still appear.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            let options = currentSourceFilterOptions
            let summaryLabel = failedSourceFilterRevision == nil ? "Active" : "Unsaved"
            let descriptions = options.activeDescriptions
            Text("\(summaryLabel): \(descriptions.isEmpty ? "No limits" : descriptions.joined(separator: " • "))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let conflict = options.qualityConflictDescription {
                Label(conflict, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Button("Use Balanced Preset") { sourceFilterPresetBinding.wrappedValue = .balanced }
                    .buttonStyle(.bordered)
            }
            if let revision = failedSourceFilterRevision {
                PlayerSourceLimitsSaveRecovery(onRetry: { recoverSourceLimits(revision, action: .retry) },
                    onUseSaved: { recoverSourceLimits(revision, action: .discard) })
            }
        }
    }

    private var sourceFilterPresetBinding: Binding<SourceFilterPreset> {
        editing($sourceFilterPreset) { preset in
            applySourceFilterPreset(preset)
            persistSourceFilters()
        }
    }

    private var currentSourceFilterOptions: SourceFilterOptions {
        SourceFilterOptions.fromStoredValues(
            presetRawValue: sourceFilterPreset.rawValue,
            hideConfirmedDownloads: sourceFilterHideDownloads, hideCamSources: sourceFilterHideCam,
            minimumSeedersRawValue: String(sourceFilterMinimumSeeders),
            maximumSizeGBRawValue: String(sourceFilterMaximumSizeGB),
            minimumQualityRawValue: sourceFilterMinimumQuality.rawValue,
            dataSaverEnabled: dataSaverEnabled, maximumQualityRawValue: sourceFilterMaximumQuality.rawValue,
            instantStreamsOnly: instantStreamsOnly
        )
    }

    private func selectMaximumSourceSize(_ size: Double) {
        guard canEditSettings, size != sourceFilterMaximumSizeGB else { return }
        sourceFilterMaximumSizeGB = size
        sourceFilterPreset = .custom
        persistSourceFilters()
    }

    private var diagnosticsSection: some View {
        sectionCard("Diagnostics") {
            Toggle("Enable Runtime Diagnostics", isOn: editing($runtimeDiagnosticsEnabled, onEdit: saveRuntimeDiagnosticsEnabled))
            Text("When enabled, the app logs resident-memory snapshots around tab switches, library reloads, and player lifecycle transitions.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var privacySection: some View {
        sectionCard("Privacy") {
            Toggle("Guest Mode", isOn: editing($guestModeEnabled, onEdit: saveGuestModeEnabled))
            Text("Guest Mode pauses watch-progress saves and Trakt scrobbling. It also hides Recent Searches and won’t add guest searches to that list.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func retrySettings() {
        guard loadState == .unavailable else { return }
        loadState = .checking
        Task { await loadSettings() }
    }

    private func recoverSourceLimits(_ revision: UInt64, action: SourceLimitRecovery) {
        guard loadState != .checking, failedSourceFilterRevision == revision else { return }
        loadState = .checking
        Task { await loadSettings(sourceLimitRecovery: (revision, action)) }
    }

    private func loadSettings(sourceLimitRecovery: (revision: UInt64, action: SourceLimitRecovery)? = nil) async {
        guard !Task.isCancelled else { return }
        loadState = .checking
        let readback: PlayerSettingsPolicy.ConfirmedReadback
        do {
            await persistenceTask?.value
            try Task.checkCancellation()
            if let recovery = sourceLimitRecovery {
                switch recovery.action {
                case .retry: try await appState.settingsManager.retryFailedSourceFilterSave(revision: recovery.revision)
                case .discard: await appState.settingsManager.discardFailedSourceFilterSave(revision: recovery.revision)
                }
            }
            if sourceLimitsOnly {
                let options = try await SourceFilterOptions.load(settings: appState.settingsManager)
                displaySavedSourceFilters(options)
                return
            }
            readback = try await PlayerSettingsPolicy.loadConfirmedSettings(from: appState.settingsManager,
                runtimeDiagnosticsFallback: appState.runtimeDiagnosticsEnabled, navigationFallback: appState.navigationLayout)
        } catch {
            let failedRevision = await appState.settingsManager.failedSourceFilterSaveRevision()
            guard !Task.isCancelled else { return }
            failedSourceFilterRevision = failedRevision
            loadState = .unavailable
            return
        }

        guard !Task.isCancelled else { return }
        let loadedSettings = readback.settings
        preferredQuality = loadedSettings.preferredQuality
        autoPlay = loadedSettings.autoPlay
        startDefaults = loadedSettings.startDefaults
        failedStartSave = false
        hardwareDecoding = loadedSettings.hardwareDecoding
        playerEngineStrategy = loadedSettings.playerEngineStrategy
        externalPlayerApp = readback.externalPlayer
        externalPlayerTemplate = loadedSettings.externalPlayerTemplate
        preferCached = loadedSettings.preferCached
        preferAtmos = loadedSettings.preferAtmos
        hdrPreference = loadedSettings.hdrPreference
        runtimeDiagnosticsEnabled = loadedSettings.runtimeDiagnosticsEnabled
        guestModeEnabled = loadedSettings.guestModeEnabled
        appState.runtimeDiagnosticsEnabled = runtimeDiagnosticsEnabled
        navigationLayout = loadedSettings.navigationLayout
        appState.navigationLayout = navigationLayout
        displaySavedSourceFilters(loadedSettings.sourceFilterOptions)
    }

    private func displaySavedSourceFilters(_ options: SourceFilterOptions) {
        sourceFilterPreset = options.preset
        instantStreamsOnly = options.instantStreamsOnly
        sourceFilterHideDownloads = options.hideConfirmedDownloads
        sourceFilterHideCam = options.hideCamSources
        sourceFilterMinimumSeeders = options.minimumSeeders
        sourceFilterMaximumSizeGB = options.maximumSizeGB ?? 0
        sourceFilterMinimumQuality = options.minimumQuality ?? .unknown
        dataSaverEnabled = options.dataSaverEnabled
        sourceFilterMaximumQuality = options.maximumQuality ?? .unknown
        submittedSourceFilters = options
        failedSourceFilterRevision = nil
        loadState = .ready
    }

    private func loadPlaybackMode() async {
        await playbackModePreference.reload(from: appState.settingsManager)
    }

    private func savePlaybackMode(_ mode: PlayerPlaybackMode) {
        Task {
            await playbackModePreference.save(mode, in: appState.settingsManager)
        }
    }

    private func savePreferredQuality(_ value: VideoQuality) {
        persist(PlayerSettingsPolicy.preferredQualityWrite(value))
    }

    private func saveAutoPlay(_ value: Bool) {
        persist(PlayerSettingsPolicy.autoPlayWrite(value))
    }

    private func saveHardwareDecoding(_ value: Bool) {
        persist(PlayerSettingsPolicy.hardwareDecodingWrite(value))
    }

    private func savePlayerEngineStrategy(_ value: PlayerEngineStrategy) {
        persist(PlayerSettingsPolicy.playerEngineStrategyWrite(value))
    }

    private func saveExternalPlayerApp(_ value: ExternalPlayerApp) {
        persist(PlayerSettingsPolicy.externalPlayerAppWrite(value))
    }

    private func saveExternalPlayerTemplate(_ value: String) {
        persist(PlayerSettingsPolicy.externalPlayerTemplateWrite(value))
    }

    private func savePreferCached(_ value: Bool) {
        persist(PlayerSettingsPolicy.preferCachedWrite(value))
    }

    private func savePreferAtmos(_ value: Bool) {
        persist(PlayerSettingsPolicy.preferAtmosWrite(value))
    }

    private func saveHDRPreference(_ value: HDRPreference) {
        persist(PlayerSettingsPolicy.hdrPreferenceWrite(value))
    }

    private func persistSourceFilters() {
        guard canEditSettings else { return }
        let options = currentSourceFilterOptions
        guard submittedSourceFilters != options else { return }
        submittedSourceFilters = options
        persist(.sourceFilters(options))
    }

    private func applySourceFilterPreset(_ preset: SourceFilterPreset) {
        guard preset != .custom else { return }
        let options = preset.defaultOptions
        sourceFilterHideDownloads = options.hideConfirmedDownloads
        sourceFilterHideCam = options.hideCamSources
        sourceFilterMinimumSeeders = options.minimumSeeders
        sourceFilterMaximumSizeGB = options.maximumSizeGB ?? 0
        sourceFilterMinimumQuality = options.minimumQuality ?? .unknown
    }

    private func saveRuntimeDiagnosticsEnabled(_ value: Bool) {
        persist(PlayerSettingsPolicy.runtimeDiagnosticsWrite(value))
    }

    private func saveGuestModeEnabled(_ value: Bool) {
        persist(PlayerSettingsPolicy.guestModeWrite(value))
    }

    private func saveNavigationLayout(_ value: NavigationLayout) {
        persist(PlayerSettingsPolicy.navigationLayoutWrite(value))
    }

    private func persist(_ write: PlayerSettingsPolicy.PersistenceWrite, isStartDefault: Bool = false) {
        let settingsManager = appState.settingsManager
        let previous = persistenceTask
        persistenceTask = Task {
            await previous?.value
            do {
                try await performPersistence(write, settingsManager: settingsManager)
                await MainActor.run {
                    applyAppStateMirrorUpdate(for: write)
                    if case .bool(let key, _) = write, key == SettingsKeys.guestModeEnabled {
                        appState.downloadsBrowseWorkspace.clearWatchState()
                        NotificationCenter.default.post(name: .guestModeDidChange, object: appState)
                    }
                    if case .sourceFilters = write { failedSourceFilterRevision = nil }
                    else { surfaceError = nil }
                }
            } catch {
                let revision: UInt64?
                if case .sourceFilters = write { revision = await settingsManager.failedSourceFilterSaveRevision() }
                else { revision = nil }
                await MainActor.run {
                    if isStartDefault { failedStartSave = true }
                    else if case .sourceFilters = write { failedSourceFilterRevision = revision }
                    else { surfaceError = AppError(error) }
                }
            }
        }
    }

    private func performPersistence(
        _ write: PlayerSettingsPolicy.PersistenceWrite,
        settingsManager: SettingsManager
    ) async throws {
        switch write {
        case .bool(let key, let value):
            try await settingsManager.setBool(key: key, value: value)
        case .string(let key, let value):
            try await settingsManager.setString(key: key, value: value)
        case .sourceFilters(let options):
            try await settingsManager.saveSourceFilterOptions(options)
        }
    }

    private func applyAppStateMirrorUpdate(for write: PlayerSettingsPolicy.PersistenceWrite) {
        guard let update = PlayerSettingsPolicy.appStateMirrorUpdate(for: write) else { return }

        switch update {
        case .runtimeDiagnosticsEnabled(let value):
            appState.runtimeDiagnosticsEnabled = value
        case .navigationLayout(let value):
            appState.navigationLayout = value
        }
    }
}

struct PlayerSettingsLoadStatus: View {
    let failed: Bool
    let onRetry: () -> Void
    var onRetrySourceSave: (() -> Void)? = nil
    var onUseSavedSourceLimits: (() -> Void)? = nil

    var body: some View {
        if failed {
            if let onRetrySourceSave {
                // The failed draft blocks reads until the viewer resolves it.
                // A generic Retry Loading action cannot do that.
                VPCard(elevation: .rest, padding: VPSpace.normal) {
                    PlayerSourceLimitsSaveRecovery(onRetry: onRetrySourceSave, onUseSaved: onUseSavedSourceLimits)
                }
            } else {
                VPStateCard(systemImage: "exclamationmark.circle", title: "Couldn’t load playback preferences",
                    message: "Your saved choices haven’t changed.", actionTitle: "Retry Loading", action: onRetry)
            }
        } else {
            InlineLoadingStatusView(title: "Loading your playback preferences…")
        }
    }
}

struct PlayerSourceLimitsSaveRecovery: View {
    let onRetry: () -> Void
    let onUseSaved: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("Source limits weren’t saved", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            if onUseSaved != nil {
                Text("Retry this edit, or discard it and keep the last saved limits.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Retry Saving Source Limits", systemImage: "arrow.clockwise", action: onRetry)
                .buttonStyle(VPButtonStyle(kind: .secondary))
            if let onUseSaved {
                Button("Use Saved Limits", systemImage: "arrow.uturn.backward", action: onUseSaved)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityHint("Discards the unsaved source limits edit.")
            }
        }
    }
}

struct PlayerStartSpeed: View {
    @Binding var selection: Float
    private let rates = PlayerControlPreferences.playbackSpeeds

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                heading.fixedSize()
                Spacer(minLength: VPSpace.tight)
                HStack(spacing: VPSpace.tight) {
                    ForEach(rates, id: \.self) { choice($0) }
                }.fixedSize()
            }
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                heading
                ViewThatFits(in: .horizontal) {
                    Grid(horizontalSpacing: VPSpace.tight, verticalSpacing: VPSpace.tight) {
                        ForEach(Array(stride(from: 0, to: rates.count, by: 3)), id: \.self) { start in
                            GridRow {
                                ForEach(rates[start...].prefix(3), id: \.self) { choice($0) }
                            }
                        }
                    }
                    FlowLayout(spacing: VPSpace.tight) {
                        ForEach(rates, id: \.self) { choice($0) }
                    }
                }
            }
        }
    }

    private var heading: some View {
        Text("Default Speed").font(VPFont.bodyEmphasis)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func choice(_ rate: Float) -> some View {
        let selected = rate == selection
        return Button { selection = rate } label: {
            Text(PlaybackStartDefaults.speedLabel(rate))
                .font(.body.weight(selected ? .bold : .medium).monospacedDigit())
                .fixedSize()
                .padding(.horizontal, VPSpace.tight)
                .frame(minWidth: VPSpace.minTapTarget, maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                .foregroundStyle(VPColor.textPrimary)
                // A chosen chip is the plum selection, not the white action fill (journey J48).
                .background {
                    if selected { VPNavSelectionBackground(isSelected: true, shape: VPPillShape()) }
                    else { VPPillShape().fill(VPColor.neutral.opacity(0.10)) }
                }
                .contentShape(VPPillShape())
        }
        .vpInteractive()
        .accessibilityLabel("Default speed \(PlaybackStartDefaults.speedLabel(rate))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.playback.speed.\(rate)")
    }
}

struct PlayerEpisodeAdvanceSettings: View {
    @Binding var autoPlayNext: Bool
    let dataSaverEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Toggle("Auto-Play Next Episode", isOn: $autoPlayNext)
            Text("Starts the next episode when this one finishes.")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if dataSaverEnabled && autoPlayNext {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Label("Streaming waits for Play Next", systemImage: "hand.tap")
                        .font(VPFont.bodyEmphasis)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Data Saver is on. Downloads Only can still advance automatically.")
                        .font(.callout)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(VPSpace.normal)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(VPColor.glassTintRest, in: RoundedRectangle(cornerRadius: VPRadius.control))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

#if os(visionOS)
struct PlayerWindowFallbackSetting: View {
    @AppStorage(PlayerWindowFallback.storageKey) private var fallback = PlayerWindowFallback.allowKSPlayer

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Toggle("Allow VPStudio Player fallback", isOn: Binding(
                get: { fallback == .allowKSPlayer },
                set: { fallback = $0 ? .allowKSPlayer : .disabled }
            ))
            .accessibilityIdentifier("settings.playback.windowFallback")
            Text(fallback == .allowKSPlayer
                 ? "Apple's player is always tried first. If it can’t open a file, VPStudio Player plays it in a window, without Apple expanded view."
                 : "Keep playback in Apple's player. If a file won’t open, try another ready version instead of switching players.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
