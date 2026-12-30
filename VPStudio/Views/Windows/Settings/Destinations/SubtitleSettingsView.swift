import SwiftUI

// MARK: - Subtitle Settings Policy

// MARK: - Subtitle Settings

struct PlaybackLanguageSettingsCard: View {
    @Environment(\.locale) private var locale
    let subtitleLanguages: String
    let audioLanguages: String
    let loaded: Set<PlaybackLanguageKind>
    let isLoading: Bool
    let onEdit: (PlaybackLanguageKind) -> Void
    let onRetry: () -> Void

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: "Playback Languages", systemImage: "globe")
                languageRow(.subtitles, saved: subtitleLanguages)
                languageRow(.audio, saved: audioLanguages)
                Text("These are defaults. Choices you save for a movie or show take priority.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !isLoading, loaded.count < 2 {
                    Button("Reload Saved Languages", action: onRetry)
                }
            }
        }
    }

    private func languageRow(_ kind: PlaybackLanguageKind, saved: String) -> some View {
        let playable = loaded.contains(kind)
        let names = PlaybackLanguageDraft(kind: kind, saved: saved).codes.map {
            PlaybackLanguageDraft.name(for: $0, locale: locale)
        }
        let fallback = kind == .subtitles ? "Device languages" : "Not set"
        let value = playable ? names.first ?? fallback : isLoading ? "Loading…" : "Couldn’t load"
        return Button { onEdit(kind) } label: {
            HStack(spacing: VPSpace.normal) {
                Image(systemName: kind.icon)
                    .foregroundStyle(VPColor.accent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(kind.title).font(.body.weight(.semibold))
                    Text(value).foregroundStyle(.secondary)
                    if playable, names.count > 1 {
                        Text(names.count == 2 ? "+ 1 backup language" : "+ \(names.count - 1) backup languages")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: VPSpace.tight)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).accessibilityHidden(true)
            }
            .frame(minHeight: VPSpace.minTapTarget)
            .padding(.horizontal, VPSpace.normal)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(isLoading || !playable)
        .accessibilityLabel(kind.title)
        .accessibilityValue(playable && !names.isEmpty ? names.joined(separator: ", ") : value)
        .accessibilityHint("Opens the language chooser.")
    }
}

struct PlaybackLanguageEditor: View {
    @State private var draft: PlaybackLanguageDraft
    @State private var query = ""
    @State private var choices: [PlaybackLanguageDraft.Choice] = []
    let initial: PlaybackLanguageDraft
    let locale: Locale
    let isSaving: Bool
    let error: AppError?
    let onCancel: () -> Void
    let onSave: (PlaybackLanguageDraft) -> Void

    init(draft: PlaybackLanguageDraft, locale: Locale, isSaving: Bool, error: AppError?,
         onCancel: @escaping () -> Void, onSave: @escaping (PlaybackLanguageDraft) -> Void) {
        _draft = State(initialValue: draft)
        initial = draft
        self.locale = locale
        self.isSaving = isSaving
        self.error = error
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = choices.filter { $0.matches(search) }
        NavigationStack {
            List {
                if let error { SettingsErrorBanner(error: error) }
                if !draft.codes.isEmpty || draft.kind == .subtitles {
                    Section {
                        if draft.kind == .subtitles {
                            if draft.codes.isEmpty {
                                Label("Using device languages", systemImage: "globe")
                            } else {
                                Button("Use Device Languages") { draft.followDeviceLanguages() }
                            }
                        }
                        ForEach(Array(draft.codes.enumerated()), id: \.element) { index, code in
                            selectedRow(code, index: index)
                        }
                    } header: {
                        Text(draft.kind == .subtitles ? "Preference Order" : "Current Preference")
                    } footer: {
                        if draft.kind == .subtitles {
                            Text("We try these in order. System accessibility caption preferences take priority when closed captions are enabled.")
                        }
                    }
                }
                Section("Find a Language") {
                    TextField("Search languages", text: $query)
                        .disableAutomaticTextEntryAdjustments()
                        .accessibilityLabel("Search languages")
                    if choices.isEmpty {
                        ProgressView()
                    } else if results.isEmpty {
                        Text("No languages match your search.").foregroundStyle(.secondary)
                    }
                    ForEach(results) { choice in
                        let selected = draft.codes.contains(choice.id)
                        Button { draft.select(choice.id) } label: {
                            HStack {
                                Text(choice.name)
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark").foregroundStyle(VPColor.accent)
                                } else if draft.kind == .subtitles {
                                    Image(systemName: "plus").foregroundStyle(.secondary)
                                }
                            }
                            .frame(minHeight: VPSpace.minTapTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .disabled(selected && (draft.kind == .subtitles || draft.codes.count == 1))
                    }
                }
            }
            .disabled(isSaving)
            .navigationTitle(draft.kind.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel).buttonStyle(VPBarButtonStyle(isText: true)).disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") { onSave(draft) }.buttonStyle(VPBarButtonStyle(isText: true))
                        .disabled(isSaving || initial == draft || !draft.canSave)
                }
            }
        }
        .task { choices = PlaybackLanguageDraft.choices(in: locale, keeping: initial.codes) }
    }

    private func selectedRow(_ code: String, index: Int) -> some View {
        let name = PlaybackLanguageDraft.name(for: code, locale: locale)
        return HStack(spacing: VPSpace.tight) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(name)
                if draft.kind == .subtitles {
                    Text(index == 0 ? "First choice" : "Backup \(index)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if draft.kind == .subtitles, draft.codes.count > 1 {
                if index > 0 {
                    Button { draft.moveToFirst(code) } label: {
                        Image(systemName: "arrow.up.to.line").frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                    }
                    .accessibilityLabel("Make \(name) first")
                }
                Button { draft.remove(code) } label: {
                    Image(systemName: "minus.circle").frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
                .accessibilityLabel("Remove \(name)")
            }
        }
        .buttonStyle(.borderless)
    }
}

struct SubtitleSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.locale) private var locale
    @State private var openSubsApiKey = ""
    @State private var preferredSubtitleLanguage = ""
    @State private var preferredAudioLanguage = "en"
    @State private var autoSearch = true
    @State private var isAutoSearchUnread = false
    @State private var savedValues = SavedSettingValues()
    @State private var fontSize: Double = 24
    @State private var subtitleOffsetMilliseconds = 0
    /// Debounced OpenSubtitles key save (see DebouncedSettingWriter).
    @State private var keyWriterBox = SubtitleKeyWriterBox()
    @State private var surfaceError: AppError?
    @State private var resetInvalidated = false
    @State private var isLoadingSettings = false
    @State private var hasLoadedOpenSubtitlesKey = false
    @State private var hasEditedOpenSubtitlesKey = false
    @AppStorage(PlayerSubtitleStyleOverride.preferenceKey) private var overrideScriptStyle = false
    @State private var captionAppearance = SubtitleTextAppearance.default
    @State private var captionAppearanceStorage = CaptionAppearanceStorageState.loading
    @State private var captionAppearanceRevision = 0
    @State private var captionSizeRevision = 0
    @State private var captionSizeSaveFailed = false
    @State private var loadedLanguages: Set<PlaybackLanguageKind> = []
    @State private var languageEditor: PlaybackLanguageKind?
    @State private var languageSaveTask: Task<Void, Never>?
    @State private var languageSaveError: AppError?

    var body: some View {
        VPPageShell(title: "Subtitles", suppressesBackgroundMaterial: true) {
            openSubtitlesSection
            languagePreferencesSection
            subtitleBehaviorSection
            appearanceSection

            if let surfaceError {
                SettingsErrorBanner(error: surfaceError)
            }
        }
        .navigationTitle("")
        .task { await loadSettings() }
        .onDisappear {
            if !resetInvalidated { flushOpenSubtitlesKey() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            resetInvalidated = true
            hasLoadedOpenSubtitlesKey = false
            hasEditedOpenSubtitlesKey = false
            captionAppearanceRevision += 1
            captionSizeRevision += 1
            captionSizeSaveFailed = false
            loadedLanguages = []
            languageSaveTask?.cancel()
            languageSaveTask = nil
            languageEditor = nil
            keyWriterBox.writer?.cancelAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appDidResetAllData)) { _ in
            resetInvalidated = false
            Task { await loadSettings() }
        }
        .sheet(item: $languageEditor, onDismiss: { languageSaveError = nil }) { kind in
            PlaybackLanguageEditor(
                draft: PlaybackLanguageDraft(kind: kind, saved: savedLanguage(for: kind)),
                locale: locale, isSaving: languageSaveTask != nil, error: languageSaveError,
                onCancel: { languageEditor = nil }, onSave: saveLanguage
            )
            .interactiveDismissDisabled(languageSaveTask != nil)
        }
        .onChange(of: autoSearch) { _, newValue in
            guard savedValues.isViewersChange(newValue, SettingsKeys.subtitleAutoSearch) else { return }
            let manager = appState.settingsManager
            Task { await persistBoolSetting(key: SettingsKeys.subtitleAutoSearch, value: newValue, settingsManager: manager) }
        }
        .onChange(of: subtitleOffsetMilliseconds) { _, newValue in
            guard !isLoadingSettings else { return }
            let manager = appState.settingsManager
            Task { await persistStringSetting(key: SettingsKeys.subtitleOffsetMilliseconds, value: String(newValue), settingsManager: manager) }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var openSubtitlesSection: some View {
        VPCard {
          VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "OpenSubtitles")
            HStack {
                SecureField("API Key", text: Binding(get: { openSubsApiKey }, set: editOpenSubtitlesKey))
                    .accessibilityLabel("OpenSubtitles API key")
                    .accessibilityHint("Enter your OpenSubtitles API key.")
                PasteFieldButton(onPaste: editOpenSubtitlesKey)
                    .accessibilityLabel("Paste OpenSubtitles API key from clipboard")
                    .accessibilityHint("Pastes the OpenSubtitles API key into the field.")
            }
            .disabled(!hasLoadedOpenSubtitlesKey)
            if !isLoadingSettings, !hasLoadedOpenSubtitlesKey {
                Text("Couldn't read the saved API key. It has not been changed.")
                    .font(.caption).foregroundStyle(.orange)
                Button("Reload Saved Key") { Task { await loadSettings() } }
            }
            HStack {
                Text("Used for OpenSubtitles search and downloads.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Link(destination: URL(string: "https://www.opensubtitles.com/consumers")!) {
                    Text("Create API Key").font(.caption.weight(.semibold))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
            }
          }
        }
    }

    private var languagePreferencesSection: some View {
        PlaybackLanguageSettingsCard(
            subtitleLanguages: preferredSubtitleLanguage, audioLanguages: preferredAudioLanguage,
            loaded: loadedLanguages, isLoading: isLoadingSettings,
            onEdit: { languageEditor = $0 }, onRetry: { Task { await loadSettings() } }
        )
    }

    @ViewBuilder
    private var subtitleBehaviorSection: some View {
        VPCard {
          VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Subtitle Behavior")
            AutomaticRequestToggle(title: "Auto-Search Subtitles", isOn: $autoSearch, isUnread: isAutoSearchUnread,
                                   readAgain: { try? await readAutoSearch() })
                .accessibilityHint("Automatically searches for subtitles when playback starts.")
          }
        }
    }

    @ViewBuilder
    private var appearanceSection: some View {
        VPCard {
          VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Appearance")
            PlayerSubtitleStyleOverrideToggle(isOn: $overrideScriptStyle)
                .disabled(resetInvalidated)
            if captionSizeSaveFailed {
                Text("Couldn’t save subtitle size. The preview still uses your choice.")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Retry Size Save") { saveCaptionSize(fontSize) }
                    .accessibilityIdentifier("settings.captions.retrySizeSave")
            }
            PlayerCaptionAppearanceControl(fontSize: fontSize, appearance: captionAppearance,
                storageState: captionAppearanceStorage, onSizeChange: saveCaptionSize,
                onChange: saveCaptionAppearance, onRetry: retryCaptionAppearance)

            Divider()
            HStack {
                Text("Sync Offset")
                Spacer()
                Text(SubtitleSettingsPolicy.formattedOffset(subtitleOffsetMilliseconds))
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(subtitleOffsetMilliseconds) },
                    set: { subtitleOffsetMilliseconds = Int($0.rounded()) }
                ),
                in: Double(SubtitleSettingsPolicy.minOffsetMilliseconds)...Double(SubtitleSettingsPolicy.maxOffsetMilliseconds),
                step: 100
            )
            .accessibilityLabel("Subtitle sync offset")
            .accessibilityValue(SubtitleSettingsPolicy.formattedOffset(subtitleOffsetMilliseconds))
            .accessibilityHint("Moves subtitle timing earlier or later by up to ten seconds for external and compatibility text captions.")
          }
        }
    }

    // MARK: - Helpers

    private func savedLanguage(for kind: PlaybackLanguageKind) -> String {
        kind == .subtitles ? preferredSubtitleLanguage : preferredAudioLanguage
    }

    private func saveLanguage(_ draft: PlaybackLanguageDraft) {
        guard !resetInvalidated, !appState.isResettingAllData, loadedLanguages.contains(draft.kind),
              languageEditor == draft.kind, languageSaveTask == nil, draft.canSave else { return }
        let value = draft.serialized
        languageSaveError = nil
        let manager = appState.settingsManager
        languageSaveTask = Task {
            do {
                try await manager.setString(key: draft.kind.settingsKey, value: value)
                guard !Task.isCancelled, !resetInvalidated else { return }
                if draft.kind == .subtitles { preferredSubtitleLanguage = value ?? "" }
                else if let value { preferredAudioLanguage = value }
                languageEditor = nil
            } catch {
                guard !Task.isCancelled, !resetInvalidated else { return }
                languageSaveError = AppError(error)
            }
            languageSaveTask = nil
        }
    }

    /// What is shown stays if it can't be read.
    private func readAutoSearch() async throws {
        let key = SettingsKeys.subtitleAutoSearch
        do {
            let saved = try await appState.settingsManager.getBool(key: key, default: SubtitleSettingsPolicy.defaultAutoSearch)
            autoSearch = savedValues.take(SubtitleSettingsPolicy.resolvedAutoSearch(saved), key, shown: autoSearch)
            isAutoSearchUnread = false
        } catch {
            if !Task.isCancelled { isAutoSearchUnread = !savedValues.knows(key) }
            throw error
        }
    }

    private func loadSettings() async {
        isLoadingSettings = true
        let sizeRevision = captionSizeRevision
        keyWriterBox.writer?.cancelAll()
        hasEditedOpenSubtitlesKey = false
        defer { isLoadingSettings = false }
        var firstError: AppError?

        do {
            openSubsApiKey = (try await appState.settingsManager.getString(key: SettingsKeys.openSubtitlesApiKey)) ?? ""
            hasLoadedOpenSubtitlesKey = true
        } catch {
            firstError = firstError ?? AppError(error)
            openSubsApiKey = ""
            hasLoadedOpenSubtitlesKey = false
        }

        do {
            let stored = try await appState.settingsManager.getString(key: SettingsKeys.subtitleLanguage)
            if !Task.isCancelled, !resetInvalidated {
                preferredSubtitleLanguage = stored ?? ""
                loadedLanguages.insert(.subtitles)
            }
        } catch {
            firstError = firstError ?? AppError(error)
            loadedLanguages.remove(.subtitles)
        }

        do {
            let stored = try await appState.settingsManager.getString(key: SettingsKeys.audioLanguage)
            if !Task.isCancelled, !resetInvalidated {
                preferredAudioLanguage = SubtitleSettingsPolicy.resolvedLanguage(stored)
                loadedLanguages.insert(.audio)
            }
        } catch {
            firstError = firstError ?? AppError(error)
            loadedLanguages.remove(.audio)
        }

        do {
            try await readAutoSearch()
        } catch {
            firstError = firstError ?? AppError(error)
        }

        do {
            let saved = try await appState.settingsManager.playerSubtitleFontSize()
            if !Task.isCancelled, !resetInvalidated, sizeRevision == captionSizeRevision {
                fontSize = SubtitleSettingsPolicy.resolvedSavedFontSize(saved)
            }
        } catch {
            if !Task.isCancelled, !resetInvalidated, sizeRevision == captionSizeRevision {
                firstError = firstError ?? AppError(error)
            }
        }

        do {
            subtitleOffsetMilliseconds = SubtitleSettingsPolicy.resolvedOffsetMilliseconds(
                try await appState.settingsManager.getString(key: SettingsKeys.subtitleOffsetMilliseconds)
            )
        } catch {
            firstError = firstError ?? AppError(error)
            subtitleOffsetMilliseconds = SubtitleSettingsPolicy.defaultOffsetMilliseconds
        }

        await loadCaptionAppearance()
        surfaceError = firstError
    }

    private func loadCaptionAppearance(retryPendingWrite: Bool = false) async {
        let revision = captionAppearanceRevision
        captionAppearanceStorage = .loading
        do {
            if retryPendingWrite { try await appState.settingsManager.retryFailedSubtitleTextAppearanceSave() }
            let saved = try await appState.settingsManager.subtitleTextAppearance()
            guard !Task.isCancelled, !resetInvalidated, revision == captionAppearanceRevision else { return }
            captionAppearance = saved
            captionAppearanceStorage = .ready
        } catch {
            guard !Task.isCancelled, !resetInvalidated, revision == captionAppearanceRevision else { return }
            captionAppearanceStorage = .loadFailed
        }
    }

    private func saveCaptionAppearance(_ appearance: SubtitleTextAppearance) {
        guard captionAppearanceStorage.permitsEditing, !resetInvalidated else { return }
        captionAppearanceRevision += 1
        let revision = captionAppearanceRevision
        captionAppearance = appearance
        let manager = appState.settingsManager
        Task { @MainActor in
            guard !resetInvalidated, revision == captionAppearanceRevision else { return }
            do {
                try await manager.saveSubtitleTextAppearance(appearance)
                guard !resetInvalidated, revision == captionAppearanceRevision else { return }
                captionAppearanceStorage = .ready
            } catch {
                guard !resetInvalidated, revision == captionAppearanceRevision else { return }
                captionAppearanceStorage = .saveFailed
            }
        }
    }

    private func saveCaptionSize(_ proposed: Double) {
        guard !isLoadingSettings, !resetInvalidated, captionAppearanceStorage.permitsEditing else { return }
        let size = SubtitleSettingsPolicy.clampedFontSize(proposed)
        guard size != fontSize || captionSizeSaveFailed else { return }
        fontSize = size
        captionSizeSaveFailed = false
        captionSizeRevision += 1
        let revision = captionSizeRevision
        let manager = appState.settingsManager
        Task { @MainActor in
            guard !resetInvalidated, revision == captionSizeRevision else { return }
            do { try await manager.savePlayerSubtitleFontSize(size, respectsGuestMode: false) }
            catch {
                guard !resetInvalidated, revision == captionSizeRevision else { return }
                captionSizeSaveFailed = true
            }
        }
    }

    private func retryCaptionAppearance() {
        if captionAppearanceStorage == .loadFailed { Task { await loadCaptionAppearance(retryPendingWrite: true) } }
        else if captionAppearanceStorage == .saveFailed { saveCaptionAppearance(captionAppearance) }
    }

    /// Half a second after typing stops, or on leaving the page.
    private var keyWriter: DebouncedSettingWriter {
        if let writer = keyWriterBox.writer { return writer }
        let settingsManager = appState.settingsManager
        let writer = DebouncedSettingWriter(delay: .milliseconds(500),
                                            isSuspended: { [appState] in appState.isResettingAllData },
                                            onError: { _ in }) { key, value in
            // persistStringSetting shows its own error.
            await persistStringSetting(key: key, value: value, settingsManager: settingsManager)
        }
        keyWriterBox.writer = writer
        return writer
    }

    private func scheduleAPISave(_ value: String) {
        keyWriter.schedule(SettingsKeys.openSubtitlesApiKey, value)
    }

    private func editOpenSubtitlesKey(_ value: String) {
        guard !isLoadingSettings, hasLoadedOpenSubtitlesKey else { return }
        openSubsApiKey = value
        hasEditedOpenSubtitlesKey = true
        scheduleAPISave(value)
    }

    private func flushOpenSubtitlesKey() {
        guard hasLoadedOpenSubtitlesKey, hasEditedOpenSubtitlesKey else { return }
        keyWriterBox.writer?.flush()
    }

    private func persistStringSetting(key: String, value: String, settingsManager: SettingsManager) async {
        do {
            try await settingsManager.setString(key: key, value: value)
            if key == SettingsKeys.openSubtitlesApiKey {
                await MainActor.run {
                    NotificationCenter.default.post(name: .openSubtitlesDidChange, object: nil)
                }
            }
            surfaceError = nil
        } catch {
            surfaceError = AppError(error)
        }
    }

    private func persistBoolSetting(key: String, value: Bool, settingsManager: SettingsManager) async {
        do {
            try await settingsManager.setBool(key: key, value: value)
            surfaceError = nil
        } catch {
            surfaceError = AppError(error)
        }
    }
}

@MainActor
final class SubtitleKeyWriterBox {
    var writer: DebouncedSettingWriter?
}
