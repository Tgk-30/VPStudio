import SwiftUI

// MARK: - Setup Wizard View

struct SetupWizardView: View {
    private static let totalStepCount = 5

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var currentStep = 0
    @State private var debridApiKey = ""
    @State private var selectedService: DebridServiceType = .realDebrid
    @State private var omdbApiKey = ""
    @State private var tmdbApiKey = ""
    @State private var omdbPlan: MetadataProviderPlan = .free
    @State private var tmdbPlan: MetadataProviderPlan = .free
    @State private var showsOptionalOMDb = false
    @State private var showsMoreCatalogOptions = false
    @State private var showsDebridExplanation = false
    @State private var selectedAIProvider: AIProviderOption = .none
    @State private var aiApiKey = ""
    @State private var selectedQuality: VideoQuality = .hd1080p
    @State private var selectedSubtitleLanguage: SubtitleLanguageOption = .none
    @State private var selectedSourceFilterPreset: SourceFilterPreset = .balanced
    @State private var savedPlaybackDefaults: SetupPlaybackDefaults?
    @State private var playbackDefaultsReadFailed = false
    @State private var playbackDefaultsLoadAttempt = 0
    @State private var guestMode: SetupGuestModeDraft
    @State private var guestModeLoadAttempt = 0
    @State private var saveError: String?
    /// Saved catalogue keys and plans that were not read, so an empty field or an untouched plan means nothing.
    @State private var unreadMetadataKeys = SetupWizardPersistencePolicy.metadataKeys
    @State private var isValidatingKey = false
    @State private var isProcessingStep = false
    @State private var seededIndexerSummary: String?
    /// What is actually saved when the last step shows (journey J40); nil until read.
    @State private var savedEssentials: SetupEssentials?
    @State private var appeared = false
    @State private var didRunQAAutoAdvance = false
    @State private var processingTask: Task<Void, Never>?
    @State private var qaAutoAdvanceTask: Task<Void, Never>?

    private struct PersistenceDependencies {
        let settingsManager: SettingsManager
        let debridManager: DebridManager
        let indexerManager: IndexerManager
    }

    private let totalSteps = Self.totalStepCount

    init(
        initialStep: Int = 0,
        initialDebridApiKey: String = "",
        initialSelectedService: DebridServiceType = .realDebrid,
        initialOMDbApiKey: String = "",
        initialTMDbApiKey: String = "",
        initialOMDbPlan: MetadataProviderPlan = .free,
        initialTMDbPlan: MetadataProviderPlan = .free,
        initialSelectedAIProvider: AIProviderOption = .none,
        initialAIAPIKey: String = "",
        initialSelectedQuality: VideoQuality? = nil,
        initialSelectedSubtitleLanguage: SubtitleLanguageOption = .none,
        initialSourceFilterPreset: SourceFilterPreset? = nil,
        initialGuestModeEnabled: Bool? = nil
    ) {
        _currentStep = State(initialValue: SetupWizardNavigationPolicy.clampedStep(
            initialStep,
            totalSteps: Self.totalStepCount
        ))
        _debridApiKey = State(initialValue: initialDebridApiKey)
        _selectedService = State(initialValue: initialSelectedService)
        _omdbApiKey = State(initialValue: initialOMDbApiKey)
        _tmdbApiKey = State(initialValue: initialTMDbApiKey)
        _omdbPlan = State(initialValue: initialOMDbPlan)
        _tmdbPlan = State(initialValue: initialTMDbPlan)
        _showsOptionalOMDb = State(initialValue: !initialOMDbApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        _showsMoreCatalogOptions = State(initialValue: !initialOMDbApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || initialSelectedAIProvider != .none)
        _selectedAIProvider = State(initialValue: initialSelectedAIProvider)
        _aiApiKey = State(initialValue: initialAIAPIKey)
        _selectedQuality = State(initialValue: initialSelectedQuality ?? .hd1080p)
        _selectedSubtitleLanguage = State(initialValue: initialSelectedSubtitleLanguage)
        _selectedSourceFilterPreset = State(initialValue: initialSourceFilterPreset ?? .balanced)
        if initialSelectedQuality != nil || initialSourceFilterPreset != nil {
            _savedPlaybackDefaults = State(initialValue: SetupPlaybackDefaults(
                quality: initialSelectedQuality ?? .hd1080p,
                sourcePreset: initialSourceFilterPreset ?? .balanced,
                subtitleLanguages: SetupWizardValidationPolicy.storedSubtitleLanguageValue(initialSelectedSubtitleLanguage)
            ))
        }
        _guestMode = State(initialValue: initialGuestModeEnabled.map(SetupGuestModeDraft.saved) ?? .loading)
    }

    private var stepTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
    }

    private var sourceFilterOnboardingSummary: String {
        switch selectedSourceFilterPreset {
        case .balanced:
            "Clean list, plenty of good choices."
        case .instant:
            "Ready-to-play options first."
        case .cinema:
            "Polished 1080p+ picks."
        case .compact:
            "A shorter list of strong matches."
        case .custom:
            "Your saved source-filter preferences."
        }
    }

    var body: some View {
        ZStack {
            // ── Cinematic background gradient ────────────────────────────────
            WizardBackgroundView(currentStep: currentStep)

            VStack(spacing: 0) {
                SetupWizardExitButton(isSaving: isCommittingStep, action: exitSetup)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, compactsStepHeader ? 12 : 20)

                // ── Step indicator dots ──────────────────────────────────────
                WizardStepIndicator(currentStep: currentStep, totalSteps: totalSteps)
                    .padding(.top, 8)
                    .padding(.bottom, compactsStepHeader ? 10 : 18)

                // ── Step content ─────────────────────────────────────────────
                ZStack {
                    if currentStep == 0 {
                        SetupWizardStepScroll { welcomeStep }
                            .transition(stepTransition)
                    }
                    // The catalogue first, then the streaming account: the order Home's set-up
                    // sentence names them in (journey J55).
                    if currentStep == SetupWizardStepIndex.catalog {
                        SetupWizardStepScroll { metadataAIStep }
                            .transition(stepTransition)
                    }
                    if currentStep == SetupWizardStepIndex.debrid {
                        SetupWizardStepScroll { debridStep }
                            .transition(stepTransition)
                    }
                    if currentStep == 3 {
                        SetupWizardStepScroll { preferencesStep }
                            .transition(stepTransition)
                    }
                    if currentStep == 4 {
                        SetupWizardStepScroll { completeStep }
                            .transition(stepTransition)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.86), value: currentStep)

                // ── Navigation buttons ───────────────────────────────────────
                VStack(alignment: .leading, spacing: 12) {
                    if let saveError {
                        Label {
                            Text(currentStep == 3 ? "Couldn’t save these preferences. \(saveError)" : saveError)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.circle")
                        }
                        .font(.footnote)
                        .foregroundStyle(currentStep == 3 ? VPColor.textPrimary : VPColor.danger)
                        .accessibilityIdentifier("setup.stepError")
                    }
                    wizardNavigation
                }
                .padding(.horizontal, 56)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
        }
        .frame(minWidth: 640, minHeight: 560)
        .interactiveDismissDisabled(isProcessingStep)
        .task {
            await preloadPersistedMetadataConfiguration()
        }
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.easeOut(duration: 0.6)) {
                    appeared = true
                }
            }

            guard SetupWizardQAAutoAdvancePolicy.shouldStartAutoAdvance(
                isEnabled: QARuntimeOptions.setupAutoAdvance,
                didRun: didRunQAAutoAdvance
            ) else { return }
            didRunQAAutoAdvance = true

            let defaults = SetupWizardQAAutoAdvancePolicy.appliedDefaults(
                omdbApiKey: omdbApiKey,
                tmdbApiKey: tmdbApiKey,
                selectedQuality: selectedQuality,
                selectedSubtitleLanguage: selectedSubtitleLanguage,
                overrideOMDbApiKey: QARuntimeOptions.setupOMDbApiKey,
                overrideTMDbApiKey: QARuntimeOptions.setupTMDbApiKey,
                overridePreferredQuality: QARuntimeOptions.setupPreferredQuality,
                overrideSubtitleLanguage: QARuntimeOptions.setupSubtitleLanguage
            )
            omdbApiKey = defaults.omdbApiKey
            tmdbApiKey = defaults.tmdbApiKey
            selectedQuality = defaults.selectedQuality
            selectedSubtitleLanguage = defaults.selectedSubtitleLanguage

            let dependencies = persistenceDependencies()
            qaAutoAdvanceTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    advanceStep()
                }

                while !Task.isCancelled {
                    let stepBeforeAdvance = await MainActor.run {
                        currentStep
                    }
                    guard SetupWizardQAAutoAdvancePolicy.shouldContinueAutoAdvance(
                        currentStep: stepBeforeAdvance,
                        totalSteps: totalSteps
                    ) else { break }
                    try? await Task.sleep(for: .milliseconds(250))
                    await handleNextStep(using: dependencies)
                    let stepAfterAdvance = await MainActor.run {
                        currentStep
                    }
                    guard stepAfterAdvance > stepBeforeAdvance else { break }
                }

                let isCompleteStep = await MainActor.run {
                    SetupWizardQAAutoAdvancePolicy.shouldDismissAfterAutoAdvance(
                        currentStep: currentStep,
                        totalSteps: totalSteps
                    )
                }
                guard !Task.isCancelled, isCompleteStep else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                exitSetup()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            processingTask?.cancel()
            processingTask = nil
            qaAutoAdvanceTask?.cancel()
            qaAutoAdvanceTask = nil
            isProcessingStep = false
            isValidatingKey = false
        }
        .onDisappear {
            processingTask?.cancel()
            processingTask = nil
            qaAutoAdvanceTask?.cancel()
            qaAutoAdvanceTask = nil
        }
    }

    // MARK: - Step 0: Welcome

    private var welcomeStep: some View {
        VStack(spacing: 16) {
            // App icon + title
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.vpRed.opacity(0.3), Color.clear],
                                center: .center,
                                startRadius: 10,
                                endRadius: 70
                            )
                        )
                        .frame(width: 84, height: 84)

                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 50))
                        .foregroundStyle(LinearGradient.vpAccent)
                        .shadow(color: .vpRed.opacity(0.4), radius: 16, y: 4)
                }

                Text("Welcome to VPStudio")
                    .vpScaledFont(32, weight: .bold)
                    .multilineTextAlignment(.center)

                Text("Your personal cinema, anywhere")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            // Feature highlight cards
            featureHighlightGrid
                .padding(.horizontal, 32)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }

    private var featureHighlightGrid: some View {
        let features = WizardFeatureHighlight.allFeatures
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns),
            spacing: 14
        ) {
            ForEach(features) { feature in
                FeatureHighlightCard(feature: feature)
            }
        }
    }

    // MARK: - Step 1: Debrid Service

    /// At the largest sizes the fields come before the explanation and the decorative mark
    /// goes, so the picker and key field sit above the fixed buttons (acceptance Turn Y).
    private var compactsStepHeader: Bool { dynamicTypeSize.isAccessibilitySize }

    /// A key step's blocks, and how it rests in the sheet. On candidate 81 each step stood
    /// between two spacers inside a 24 pt stack, which forced 36 pt above and below it: a step
    /// of 386 pt then overflowed its 418 pt and scrolled, with its last row in the fade. Now
    /// the step is centred above the reach of the fade (`SetupWizardScrollFadePolicy
    /// .restClearance`) and scrolls only when it really is taller. At the largest sizes it
    /// starts at the top, with closer blocks.
    private var keyStepSpacing: CGFloat { compactsStepHeader ? 12 : 24 }
    private var keyStepRowSpacing: CGFloat { compactsStepHeader ? 8 : 12 }
    private func keyStep<Blocks: View>(@ViewBuilder _ blocks: () -> Blocks) -> some View {
        VStack(spacing: 0) {
            if !compactsStepHeader { Spacer(minLength: 0) }
            VStack(spacing: keyStepSpacing, content: blocks)
            Spacer(minLength: 0)
            // A fixed strip, not the lower spacer's minimum: two spacers share what is left
            // equally, so a minimum on one only pinned it (run 87: 25 pt above the step, 28
            // under it, and its last row exactly on the limit).
            if !compactsStepHeader { Color.clear.frame(height: SetupWizardScrollFadePolicy.restClearance) }
        }
        .padding(.horizontal, 32)
    }

    private var debridDescription: some View {
        Text("A debrid service unlocks high-quality cached streams. Recommended, but optional.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
    }

    private var debridExplanation: some View {
        SetupRevealingDisclosure(id: "setup.debrid.explanation", isExpanded: $showsDebridExplanation) {
            // At the largest sizes the step's one-line description lives here, so the step fits
            // above the Back / Skip bar (batch 7: its last line was under the bar).
            if compactsStepHeader {
                Text("A debrid service unlocks high-quality cached streams. Recommended, but optional.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            }
            Text("Debrid services act as premium download managers that cache popular files on fast servers. When you search for content, the debrid service checks if it already has a cached copy to enable fast streaming. You can skip this step and add a service later in Settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.circle")
                    .font(.caption)
                Text("What's a debrid service?")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 420)
        .tint(.secondary)
    }

    private var debridStep: some View {
        keyStep {
            // Header
            VStack(spacing: compactsStepHeader ? 6 : 10) {
                if !compactsStepHeader {
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 40))
                        .foregroundStyle(LinearGradient.vpAccent)
                }

                Text("Connect a Debrid Service")
                    .font(.title2)
                    .fontWeight(.bold)

                if !compactsStepHeader { debridDescription }
                if compactsStepHeader { debridExplanation }
            }

            // Service picker + API key, and the explanation close under them: it is their note.
            VStack(spacing: keyStepRowSpacing) {
            VStack(spacing: 16) {
                // Service picker with glass styling. At the largest sizes the step's title names
                // it and the picker has the row to itself, so "Real-Debrid" keeps one line.
                HStack {
                    if !compactsStepHeader {
                        Text("Service")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    Picker("", selection: $selectedService) {
                        ForEach(DebridServiceType.allCases) { service in
                            Text(service.displayName).tag(service)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.white)
                    .accessibilityLabel("Debrid service")
                    .accessibilityHint("Choose the debrid provider to connect.")
                    .frame(maxWidth: compactsStepHeader ? .infinity : nil, alignment: .leading)
                    .onChange(of: selectedService) { previousProvider, nextProvider in
                        debridApiKey = SetupWizardCredentialBindingPolicy.credentialAfterProviderChange(
                            debridApiKey,
                            from: previousProvider,
                            to: nextProvider
                        )
                        saveError = nil
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.28), .white.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }

                // API key field
                HStack(spacing: 8) {
                    SecureField("API Key", text: $debridApiKey)
                        .textFieldStyle(.plain)
                    PasteFieldButton { debridApiKey = $0 }
                        .accessibilityLabel("Paste debrid API key from clipboard")
                        .accessibilityHint("Pastes the debrid API key into the setup field.")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.28), .white.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }

            }
            .frame(maxWidth: compactsStepHeader ? .infinity : 420)

            // Expandable explanation; at the largest sizes it sits under the title, where the
            // fold can't cut it (acceptance Turn AA).
            if !compactsStepHeader { debridExplanation }
            }
        }
    }

    // MARK: - Step 2: Metadata & AI

    private var metadataDescription: some View {
        Text(SetupWizardCopy.catalogReason)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            // The sheet's whole width at the largest sizes: two lines instead of three.
            .frame(maxWidth: compactsStepHeader ? .infinity : 420)
    }

    private var metadataAIStep: some View {
        keyStep {
            // ── Metadata API Key Section ────────────────────────────────
            VStack(spacing: compactsStepHeader ? 6 : 10) {
                if !compactsStepHeader {
                    Image(systemName: "film")
                        .font(.system(size: 40))
                        .foregroundStyle(LinearGradient.vpAccent)
                }

                Text(SetupWizardCopy.catalogTitle)
                    .font(.title2)
                    .fontWeight(.bold)

                // One line: what the key is for (journey J56).
                metadataDescription
            }

            // The field, its note, its link and the row for everything else: one block.
            VStack(spacing: keyStepRowSpacing) {
            VStack(spacing: keyStepRowSpacing) {
                HStack(spacing: 8) {
                    SecureField("TMDB API key or read token", text: $tmdbApiKey)
                        .textFieldStyle(.plain)
                    PasteFieldButton { tmdbApiKey = $0 }
                        .accessibilityLabel("Paste TMDB API key from clipboard")
                        .accessibilityHint("Pastes the TMDB key into the setup field.")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, compactsStepHeader ? 8 : 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))

                // Directly under the field, clear of the step's lower fade (journey J41).
                if metadataStepSkips {
                    Text(SetupWizardValidationPolicy.metadataSkipNote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    openURL(MetadataSettingsPolicy.tmdbAPIKeyURL)
                } label: {
                    Label("Get TMDB API Key", systemImage: "arrow.up.right.square")
                        .font(.caption.weight(.medium))
                        .frame(minHeight: SetupWizardValidationPolicy.linkTargetHeight)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(LinearGradient.vpAccent)
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif

            }
            .frame(maxWidth: compactsStepHeader ? .infinity : 420)

            // Everything a new user can leave for later sits behind one row, which is also the
            // sign that the step continues (journey J56): TMDB images, OMDb ratings and the AI
            // Assistant.
            SetupRevealingDisclosure(id: "setup.catalog.more", isExpanded: $showsMoreCatalogOptions) {
                VStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("TMDB images")
                            .font(.caption)
                            .fontWeight(.semibold)
                        SetupPlanChoice(label: "TMDB images", selection: $tmdbPlan,
                                        options: [("Standard", .free), ("Expanded", .paid)])
                        Text(MetadataSettingsPolicy.tmdbPlanDescription(for: tmdbPlan))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    SetupRevealingDisclosure(id: "setup.catalog.omdb", isExpanded: $showsOptionalOMDb) {
                        VStack(spacing: 10) {
                            HStack(spacing: 8) {
                                SecureField("OMDb API Key", text: $omdbApiKey)
                                    .textFieldStyle(.plain)
                                PasteFieldButton { omdbApiKey = $0 }
                                    .accessibilityLabel("Paste OMDb API key from clipboard")
                                    .accessibilityHint("Pastes the OMDb API key into the setup field.")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [.white.opacity(0.28), .white.opacity(0.06)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1
                                    )
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text("OMDb Plan")
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                SetupPlanChoice(label: "OMDb Plan", selection: $omdbPlan,
                                                options: [("Free", .free), ("Paid", .paid)])
                                Text(MetadataSettingsPolicy.omdbPlanDescription(for: omdbPlan))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: 420, alignment: .leading)

                            Button {
                                openURL(MetadataSettingsPolicy.omdbAPIKeyURL)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.caption.weight(.semibold))
                                    Text("Get OMDb API Key")
                                        .font(.caption)
                                        .fontWeight(.medium)
                                }
                                .foregroundStyle(LinearGradient.vpAccent)
                                .frame(minHeight: SetupWizardValidationPolicy.linkTargetHeight)
                                .padding(.horizontal, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            #if os(visionOS)
                            .hoverEffect(.highlight)
                            #endif
                        }
                        .padding(.top, 10)
                    } label: {
                        Text("OMDb ratings (optional)")
                            .font(.caption.weight(.semibold))
                    }
                    .tint(.secondary)
                    // ── AI Assistant Section ─────────────────────────────────────
                    VStack(spacing: 10) {
                        Divider()
                            .padding(.vertical, 4)

                        if !compactsStepHeader {
                            Image(systemName: "brain")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                        }

                        Text("AI Assistant")
                            .font(.headline)
                            .fontWeight(.semibold)

                        Text("Add an AI provider key for smart recommendations and content analysis.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }

                    VStack(spacing: 12) {
                        // Provider picker
                        HStack {
                            Text("Provider")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("", selection: $selectedAIProvider) {
                                ForEach(AIProviderOption.allCases) { provider in
                                    Text(provider.displayName).tag(provider)
                                }
                            }
                            .pickerStyle(.menu)
                            .frame(maxWidth: 220)
                            .accessibilityLabel("AI provider")
                            .accessibilityHint("Choose an optional AI provider for recommendations and analysis.")
                            .onChange(of: selectedAIProvider) { previousProvider, nextProvider in
                                aiApiKey = SetupWizardCredentialBindingPolicy.credentialAfterProviderChange(
                                    aiApiKey,
                                    from: previousProvider,
                                    to: nextProvider
                                )
                                saveError = nil
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1
                                )
                        }

                        // Conditional API key field
                        if selectedAIProvider != .none {
                            HStack(spacing: 8) {
                                SecureField("\(selectedAIProvider.displayName) API Key", text: $aiApiKey)
                                    .textFieldStyle(.plain)
                                PasteFieldButton { aiApiKey = $0 }
                                    .accessibilityLabel("Paste \(selectedAIProvider.displayName) API key from clipboard")
                                    .accessibilityHint("Pastes the AI API key into the setup field.")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [.white.opacity(0.28), .white.opacity(0.06)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1
                                    )
                            }
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                            .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85), value: selectedAIProvider)
                        }

                        Text("Optional — you can configure this later in Settings.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: 420)
                }
                .padding(.top, 10)
            } label: {
                Text("More options")
                    .font(.caption.weight(.semibold))
            }
            .tint(.secondary)
            .frame(maxWidth: compactsStepHeader ? .infinity : 420)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85), value: selectedAIProvider)
    }

    // MARK: - Step 3: Preferences

    private var preferencesStep: some View {
            VStack(spacing: 12) {
                // Header. No large symbol on this step: with it the fourth setting (Guest Mode) sat
                // entirely under the Back/Continue bar at the standard size (journey J82).
                VStack(spacing: 8) {
                    Text("Quick Defaults")
                        .font(.title2)
                        .fontWeight(.bold)

                    // True on a new install and on a later run of setup (journey J57).
                    Text("Choose your defaults. You can change them later in Settings.")
                        .vpScaledFont(15, weight: .medium, relativeTo: .subheadline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                }

                // Preference rows
                VStack(spacing: 8) {
                    Group {
                        if let savedPlaybackDefaults {
                            SetupPlaybackDefaultsRows(saved: savedPlaybackDefaults, quality: $selectedQuality,
                                sourcePreset: $selectedSourceFilterPreset, subtitleLanguage: $selectedSubtitleLanguage,
                                sourceDescription: sourceFilterOnboardingSummary)
                        } else {
                            SetupPlaybackDefaultsStatusRow(failed: playbackDefaultsReadFailed) {
                                playbackDefaultsReadFailed = false
                                playbackDefaultsLoadAttempt += 1
                            }
                        }
                    }
                    .disabled(isProcessingStep)
                    .task(id: playbackDefaultsLoadAttempt) { await loadPlaybackDefaults() }

                    SetupGuestModeRow(draft: $guestMode, retry: retryGuestModeLoad)
                        .disabled(isProcessingStep)
                        .task(id: guestModeLoadAttempt) {
                            await loadGuestMode()
                        }
                }
                .frame(maxWidth: 560)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 12)
    }

    // MARK: - Step 4: Completion

    private var completeStep: some View {
        WizardCompletionContent(
            selectedService: selectedService,
            debridApiKey: debridApiKey,
            omdbApiKey: omdbApiKey,
            tmdbApiKey: tmdbApiKey,
            omdbPlan: omdbPlan,
            tmdbPlan: tmdbPlan,
            selectedAIProvider: selectedAIProvider,
            selectedQuality: selectedQuality,
            selectedSubtitleLanguage: selectedSubtitleLanguage,
            selectedSourceFilterPreset: selectedSourceFilterPreset,
            verifiedPlaybackDefaults: savedPlaybackDefaults != nil,
            guestModeEnabled: guestMode.value == true,
            seededIndexerSummary: seededIndexerSummary,
            essentials: savedEssentials,
            onAddMissing: { missing in moveToStep(missing.step) }
        )
        .task(id: currentStep) {
            guard currentStep == totalSteps - 1 else { return }
            let catalog = (try? await appState.settingsManager.getMetadataProviderConfiguration())?.isConfigured
            let debrid = (try? await appState.database.fetchAllDebridConfigs()).map { $0.contains { $0.isActive } }
            guard !Task.isCancelled, let catalog, let debrid else { return }
            savedEssentials = SetupEssentials(hasCatalog: catalog, hasDebrid: debrid)
        }
    }

    // MARK: - Navigation

    private var wizardNavigation: some View {
        HStack {
            if currentStep == 0 {
                Spacer()
                WizardAccentButton(title: "Get Started", icon: "arrow.forward") {
                    advanceStep()
                }
            }
            if SetupWizardNavigationPolicy.showsBackButton(currentStep: currentStep, totalSteps: totalSteps) {
                Button {
                    moveToStep(currentStep - 1)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.backward")
                            .font(.caption.weight(.semibold))
                        Text("Back")
                    }
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.white.opacity(0.94))
                    .frame(minWidth: 74, minHeight: VPSpace.minTapTarget, alignment: .center)
                    .padding(.horizontal, 18)
                    .background(.ultraThinMaterial, in: VPPillShape())
                    .overlay {
                        VPPillShape()
                            .strokeBorder(.white.opacity(0.16), lineWidth: 0.8)
                            .allowsHitTesting(false)
                    }
                    .contentShape(VPPillShape())
                }
                .buttonStyle(.plain)
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
                .accessibilityHint("Returns to the previous setup step.")
                .disabled(isProcessingStep)
            }

            Spacer()

            if SetupWizardNavigationPolicy.showsContinueButton(currentStep: currentStep, totalSteps: totalSteps) {
                WizardAccentButton(
                    title: continueButtonTitle,
                    icon: continueButtonIcon,
                    isLoading: isProcessingStep,
                    isDisabled: isProcessingStep
                ) {
                    startProcessingStep()
                }
                .accessibilityHint("Saves this step and continues.")
            } else if SetupWizardNavigationPolicy.showsStartExploringButton(currentStep: currentStep, totalSteps: totalSteps) {
                WizardAccentButton(title: "Start Exploring", icon: "sparkles") {
                    exitSetup()
                }
                .accessibilityHint("Closes setup and opens the app.")
            }
        }
    }

    // MARK: - Actions

    private var isCommittingStep: Bool { isProcessingStep && !isValidatingKey }

    private func exitSetup() {
        guard !isCommittingStep else { return }
        processingTask?.cancel()
        qaAutoAdvanceTask?.cancel()
        dismiss()
    }

    private func loadGuestMode() async {
        guard guestMode == .loading else { return }
        do {
            let enabled = try await appState.settingsManager.getBool(key: SettingsKeys.guestModeEnabled)
            guard !Task.isCancelled, guestMode == .loading else { return }
            guestMode = .saved(enabled)
        } catch {
            guard !Task.isCancelled, guestMode == .loading else { return }
            guestMode = .unavailable
        }
    }

    private func retryGuestModeLoad() {
        guestMode = .loading
        guestModeLoadAttempt += 1
    }

    private func loadPlaybackDefaults() async {
        guard savedPlaybackDefaults == nil, !playbackDefaultsReadFailed else { return }
        do {
            let saved = try await appState.settingsManager.setupPlaybackDefaults()
            guard !Task.isCancelled, savedPlaybackDefaults == nil, !playbackDefaultsReadFailed else { return }
            savedPlaybackDefaults = saved
            selectedQuality = didRunQAAutoAdvance ? (QARuntimeOptions.setupPreferredQuality ?? saved.quality) : saved.quality
            selectedSourceFilterPreset = saved.sourcePreset
        } catch {
            guard !Task.isCancelled, savedPlaybackDefaults == nil else { return }
            playbackDefaultsReadFailed = true
        }
    }

    private func advanceStep() {
        moveToStep(currentStep + 1)
    }

    private func moveToStep(_ nextStep: Int) {
        let transition = SetupWizardTransitionPolicy.transition(
            currentStep: currentStep,
            requestedStep: nextStep,
            totalSteps: totalSteps,
            reduceMotion: reduceMotion
        )
        guard transition.shouldUpdate else { return }
        saveError = nil
        guard transition.shouldAnimate else {
            currentStep = transition.targetStep
            return
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) {
            currentStep = transition.targetStep
        }
    }

    private func handleNextStep(using dependencies: PersistenceDependencies) async {
        // Keep only one validation/save in flight, including QA advances.
        guard !isProcessingStep else { return }
        isProcessingStep = true
        defer { isProcessingStep = false }
        saveError = nil
        let normalizedApiKey = DebridKeyValidationPolicy.normalize(debridApiKey)
        let debridProvider = selectedService

        if currentStep == SetupWizardStepIndex.debrid {
            let formatResult = DebridKeyValidationPolicy.formatCheck(
                for: debridProvider,
                key: normalizedApiKey
            )
            let decision = SetupWizardStepPolicy.debridStepOutcome(
                formatResult: formatResult,
                tokenIsEmpty: normalizedApiKey.isEmpty
            )

            switch decision {
            case .skip:
                break // Allow continuing without a debrid service.
            case .blockFormat(let message):
                saveError = message
                return
            case .validate:
                // Live-validate the key before persisting anything. This uses the
                // SAME pattern as DebridSettingsView.validateConnection: build a
                // transient service and call validateToken(). Only on success do
                // we persist the secret + config and initialize the manager.
                isValidatingKey = true
                defer { isValidatingKey = false }

                let service = makeDebridService(type: debridProvider, token: normalizedApiKey)
                do {
                    let isValid = try await service.validateToken()
                    guard !Task.isCancelled else { return }
                    guard selectedService == debridProvider,
                          DebridKeyValidationPolicy.normalize(debridApiKey) == normalizedApiKey else {
                        return
                    }
                    guard isValid else {
                        saveError = DebridSettingsPolicy.rejectedMessage(for: debridProvider)
                        return
                    }
                } catch {
                    guard !Task.isCancelled, selectedService == debridProvider,
                          DebridKeyValidationPolicy.normalize(debridApiKey) == normalizedApiKey else {
                        return
                    }
                    saveError = SetupWizardErrorPresentationPolicy.displayMessage(for: error)
                    return
                }

                isValidatingKey = false
                let configId = UUID().uuidString
                do {
                    let config = DebridConfig(
                        id: configId,
                        serviceType: debridProvider,
                        apiTokenRef: "",
                        isActive: true,
                        priority: 0,
                        createdAt: Date(),
                        updatedAt: Date()
                    )
                    _ = try await dependencies.debridManager.persistConfiguration(
                        config,
                        token: normalizedApiKey
                    )
                    try await dependencies.debridManager.initialize()
                    guard !Task.isCancelled else { return }
                } catch {
                    saveError = SetupWizardErrorPresentationPolicy.displayMessage(for: error)
                    return
                }
            }
        }

        if currentStep == SetupWizardStepIndex.catalog, SetupWizardValidationPolicy.metadataStepSkips(omdbApiKey: omdbApiKey, tmdbApiKey: tmdbApiKey) {
            // Skip for Now: leave any saved catalogue keys as they are; keep an AI choice.
            if let write = SetupWizardPersistencePolicy.skippedMetadataAIWrite(selectedAIProvider: selectedAIProvider,
                                                                               aiApiKey: aiApiKey) {
                do {
                    try await dependencies.settingsManager.setValue(write.providerRawValue, forKey: SettingsKeys.defaultAIProvider)
                    if let key = write.aiKeyWrite {
                        try await dependencies.settingsManager.setValue(key.apiKey, forKey: key.settingsKey)
                    }
                    NotificationCenter.default.post(name: .settingsDidChange, object: nil)
                    NotificationCenter.default.post(name: .discoverAISettingsDidChange, object: nil)
                } catch {
                    saveError = SetupWizardErrorPresentationPolicy.displayMessage(for: error)
                    return
                }
            }
        } else if currentStep == SetupWizardStepIndex.catalog {
            let plan = SetupWizardPersistencePolicy.metadataSavePlan(
                omdbApiKey: omdbApiKey,
                tmdbApiKey: tmdbApiKey,
                omdbPlan: omdbPlan,
                tmdbPlan: tmdbPlan,
                selectedAIProvider: selectedAIProvider,
                aiApiKey: aiApiKey
            )
            guard case .save(let metadata) = plan else {
                if case .invalid(let message) = plan {
                    saveError = message
                }
                return
            }

            do {
                try await SetupWizardPersistencePolicy.saveMetadataKeys(
                    metadata, unread: unreadMetadataKeys, to: dependencies.settingsManager
                )
                NotificationCenter.default.post(name: .metadataApiKeyDidChange, object: nil)

                // Without a choice here the saved provider stays: the wizard does not show it.
                if let provider = metadata.defaultAIProviderRawValue {
                    try await dependencies.settingsManager.setValue(provider, forKey: SettingsKeys.defaultAIProvider)
                }

                // Save AI key if a provider is selected and key is provided
                if let aiKeyWrite = metadata.aiKeyWrite {
                    try await dependencies.settingsManager.setValue(
                        aiKeyWrite.apiKey,
                        forKey: aiKeyWrite.settingsKey
                    )
                }
                NotificationCenter.default.post(name: .settingsDidChange, object: nil)
                NotificationCenter.default.post(name: .discoverAISettingsDidChange, object: nil)
            } catch {
                saveError = SetupWizardErrorPresentationPolicy.displayMessage(for: error)
                return
            }
        }

        if currentStep == 3 {
            if didRunQAAutoAdvance { await loadPlaybackDefaults() }
            let edits = SetupWizardPersistencePolicy.playbackEdits(saved: savedPlaybackDefaults,
                selectedQuality: selectedQuality, selectedSubtitleLanguage: selectedSubtitleLanguage,
                selectedSourceFilterPreset: selectedSourceFilterPreset)
            do {
                if let savedPlaybackDefaults, !edits.isEmpty {
                    try await dependencies.settingsManager.saveSetupPlaybackDefaults(edits)
                    self.savedPlaybackDefaults = SetupPlaybackDefaults(
                        quality: edits.quality ?? savedPlaybackDefaults.quality,
                        sourcePreset: edits.sourcePreset ?? savedPlaybackDefaults.sourcePreset,
                        subtitleLanguages: edits.subtitleLanguage ?? savedPlaybackDefaults.subtitleLanguages)
                }
                if let enabled = try await guestMode.persistChange(using: dependencies.settingsManager) {
                    guestMode = .saved(enabled)
                    appState.downloadsBrowseWorkspace.clearWatchState()
                    NotificationCenter.default.post(name: .guestModeDidChange, object: appState)
                }
                await seedIndexerDefaultsIfNeeded(using: dependencies.indexerManager)
            } catch {
                saveError = SetupWizardErrorPresentationPolicy.displayMessage(for: error)
                return
            }
        }

        guard !Task.isCancelled else { return }
        advanceStep()
    }

    /// Seeds default search providers on the way to the completion step, but only
    /// when the user has none yet. Failures are non-fatal — onboarding should not
    /// be blocked by indexer seeding, so we just skip the summary row.
    /// Re-running the wizard must start from the saved configuration, not blank
    /// fields — advancing step 2 writes every metadata field, so empty defaults
    /// would wipe a working TMDb key and silently downgrade saved plans to Free.
    /// Only fills untouched fields; explicit init seeding (QA) is respected.
    private func preloadPersistedMetadataConfiguration() async {
        let settingsManager = appState.settingsManager
        let saved = await SetupWizardPersistencePolicy.savedMetadataKeys(in: settingsManager)
        unreadMetadataKeys = saved.unread
        if omdbApiKey.isEmpty, let key = saved.omdb { omdbApiKey = key }
        if tmdbApiKey.isEmpty, let key = saved.tmdb { tmdbApiKey = key }
        if let plan = saved.omdbPlan { omdbPlan = plan }
        if let plan = saved.tmdbPlan { tmdbPlan = plan }
    }

    private func seedIndexerDefaultsIfNeeded(using manager: IndexerManager) async {
        do {
            let existing = try await appState.database.fetchAllIndexerConfigs()
            guard let seed = SetupWizardIndexerSeedingPolicy.seedPlan(existingConfigs: existing) else {
                return
            }
            _ = try await manager.persistConfigurations(seed)
            guard !Task.isCancelled else { return }
            seededIndexerSummary = SetupWizardIndexerSeedingPolicy.completionSummary(for: seed)
        } catch {
            // Non-fatal: leave the summary unset and continue onboarding.
            seededIndexerSummary = nil
        }
    }

    private func makeDebridService(type: DebridServiceType, token: String) -> any DebridServiceProtocol {
        DebridSettingsPolicy.makeDebridService(type: type, token: token)
    }

    private func persistenceDependencies() -> PersistenceDependencies {
        PersistenceDependencies(
            settingsManager: appState.settingsManager,
            debridManager: appState.debridManager,
            indexerManager: appState.indexerManager
        )
    }

    private func startProcessingStep() {
        guard !appState.isResettingAllData, processingTask == nil, !isProcessingStep else { return }
        let dependencies = persistenceDependencies()
        processingTask = Task { @MainActor in
            defer { processingTask = nil }
            guard !Task.isCancelled else { return }
            await handleNextStep(using: dependencies)
        }
    }

    /// No catalogue key typed on the metadata step: the step is skipped, not blocked.
    private var metadataStepSkips: Bool {
        currentStep == SetupWizardStepIndex.catalog && SetupWizardValidationPolicy.metadataStepSkips(omdbApiKey: omdbApiKey, tmdbApiKey: tmdbApiKey)
    }

    private var continueButtonTitle: String {
        metadataStepSkips ? "Skip for Now" : SetupWizardValidationPolicy.continueButtonTitle(
            currentStep: currentStep,
            debridApiKey: debridApiKey
        )
    }

    private var continueButtonIcon: String {
        metadataStepSkips ? "forward" : SetupWizardValidationPolicy.continueButtonIcon(
            currentStep: currentStep,
            debridApiKey: debridApiKey
        )
    }
}

enum SetupGuestModeDraft: Equatable {
    case loading
    case unavailable
    case ready(original: Bool, edited: Bool)

    static func saved(_ enabled: Bool) -> Self {
        .ready(original: enabled, edited: enabled)
    }

    var value: Bool? {
        guard case .ready(_, let edited) = self else { return nil }
        return edited
    }

    mutating func edit(_ enabled: Bool) {
        guard case .ready(let original, _) = self else { return }
        self = .ready(original: original, edited: enabled)
    }

    func persistChange(using settings: SettingsManager) async throws -> Bool? {
        guard case .ready(let original, let edited) = self, original != edited else { return nil }
        try Task.checkCancellation()
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: edited)
        return edited
    }
}

struct SetupWizardExitButton: View {
    let isSaving: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Exit Setup", systemImage: "xmark")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .keyboardShortcut(.cancelAction)
        .accessibilityHint("Returns to the app. Steps you already saved are kept.")
        .disabled(isSaving)
    }
}

struct SetupGuestModeRow: View {
    @Binding var draft: SetupGuestModeDraft
    let retry: () -> Void

    var body: some View {
        WizardPreferenceRow(icon: "person.crop.circle", title: "Guest Mode", subtitle: subtitle, wrapsHelp: true) {
            switch draft {
            case .loading:
                ProgressView()
                    .accessibilityLabel("Checking Guest Mode")
            case .unavailable:
                Button("Retry", action: retry)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Retry checking Guest Mode")
            case .ready:
                Toggle("", isOn: Binding(
                    get: { draft.value == true },
                    set: { draft.edit($0) }
                ))
                .controlSize(.large)
                .tint(Color.vpRed)
                .labelsHidden()
                .accessibilityLabel("Guest Mode")
                .accessibilityHint("Stops watch progress and scrobbling while on.")
            }
        }
    }

    private var subtitle: String? {
        switch draft {
        case .loading: "Checking the saved setting…"
        case .unavailable: "Couldn’t read the saved setting. Continue to leave it unchanged."
        case .ready: "Watch without saving progress or scrobbling."
        }
    }
}

struct SetupPlaybackDefaultsRows: View {
    @Environment(\.locale) private var locale
    let saved: SetupPlaybackDefaults
    @Binding var quality: VideoQuality
    @Binding var sourcePreset: SourceFilterPreset
    @Binding var subtitleLanguage: SubtitleLanguageOption
    let sourceDescription: String

    var body: some View {
        VStack(spacing: 14) {
            WizardPreferenceRow(icon: "tv", title: "Preferred Quality",
                                subtitle: quality == .unknown ? "Automatic · No preferred resolution"
                                    : "Prefer \(quality.rawValue) when several streams are ready.", wrapsHelp: true) {
                Picker("Preferred Quality", selection: $quality) {
                    ForEach(VideoQuality.allCases, id: \.self) { quality in
                        Text(quality == .unknown ? "Automatic" : quality.rawValue).tag(quality)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(minHeight: 44)
            }
            WizardPreferenceRow(icon: "line.3.horizontal.decrease", title: "Source Filters",
                                subtitle: "\(sourcePreset.displayName) · \(sourceDescription)", wrapsHelp: true) {
                Picker("Source Filters", selection: $sourcePreset) {
                    ForEach(SourceFilterPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(minHeight: 44)
            }
            WizardPreferenceRow(icon: "captions.bubble", title: "Subtitle Languages",
                                subtitle: subtitleDescription, wrapsHelp: true) {
                Picker("Subtitle Languages", selection: $subtitleLanguage) {
                    ForEach(SubtitleLanguageOption.allCases) { language in
                        Text(language == .none ? "Keep Current" : language.displayName).tag(language)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(minHeight: 44)
                .accessibilityHint("Choose one preferred language or keep your current language list.")
            }
        }
    }

    private var subtitleDescription: String {
        if subtitleLanguage != .none {
            return "Use \(subtitleLanguage.displayName) as the preferred language. Manage backups in Settings."
        }
        let codes = PlaybackLanguageDraft(kind: .subtitles, saved: saved.subtitleLanguages ?? "").codes
        let names = codes.prefix(3).map {
            PlaybackLanguageDraft.name(for: $0, locale: locale)
        }
        var list = names.isEmpty ? "Device languages" : names.joined(separator: ", ")
        if codes.count > names.count { list += " + \(codes.count - names.count) more" }
        return "Keeping: \(list)"
    }
}

struct SetupPlaybackDefaultsStatusRow: View {
    let failed: Bool
    let retry: () -> Void

    var body: some View {
        WizardPreferenceRow(icon: "slider.horizontal.3", title: "Saved Defaults",
            subtitle: failed ? "Couldn’t check saved defaults. Continue to keep them unchanged." : "Checking your current playback settings…",
            wrapsHelp: true) {
            if failed {
                Button("Retry", action: retry)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Retry checking saved defaults")
            }
        }
    }
}

// MARK: - Wizard Background

private struct WizardBackgroundView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let currentStep: Int
    @State private var gradientPhase: CGFloat = 0

    var body: some View {
        ZStack {
            #if os(visionOS)
            Rectangle()
                .fill(.regularMaterial)
                .ignoresSafeArea()
                .overlay(Color.black.opacity(0.78).ignoresSafeArea())
            #else
            Color.black.ignoresSafeArea()
            #endif

            // Animated ambient gradient
            Canvas { context, size in
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.35)
                let radius = max(size.width, size.height) * 0.7

                let phase = gradientPhase
                let offsetX = cos(phase * .pi * 2) * size.width * 0.08
                let offsetY = sin(phase * .pi * 2) * size.height * 0.06

                context.fill(
                    Path(ellipseIn: CGRect(
                        x: center.x - radius * 0.5 + offsetX,
                        y: center.y - radius * 0.4 + offsetY,
                        width: radius,
                        height: radius * 0.8
                    )),
                    with: .radialGradient(
                        Gradient(colors: [
                            Color.vpRed.opacity(0.08),
                            Color.vpRed.opacity(0.03),
                            Color.clear,
                        ]),
                        center: CGPoint(
                            x: center.x + offsetX,
                            y: center.y + offsetY
                        ),
                        startRadius: 0,
                        endRadius: radius * 0.5
                    )
                )

                // Secondary subtle blue-ish ambient
                let center2 = CGPoint(
                    x: size.width * 0.7 - offsetX * 0.5,
                    y: size.height * 0.6 - offsetY * 0.5
                )
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: center2.x - radius * 0.35,
                        y: center2.y - radius * 0.3,
                        width: radius * 0.7,
                        height: radius * 0.6
                    )),
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.2, green: 0.1, blue: 0.3).opacity(0.06),
                            Color.clear,
                        ]),
                        center: center2,
                        startRadius: 0,
                        endRadius: radius * 0.35
                    )
                )
            }
            .ignoresSafeArea()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: currentStep)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 12).repeatForever(autoreverses: true)) {
                gradientPhase = 1.0
            }
        }
    }
}

// MARK: - Step Indicator

private struct WizardStepIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let currentStep: Int
    let totalSteps: Int

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<totalSteps, id: \.self) { index in
                Capsule()
                    .fill(index <= currentStep
                        ? AnyShapeStyle(LinearGradient.vpAccent)
                        : AnyShapeStyle(Color.white.opacity(0.2)))
                    .frame(width: index == currentStep ? 28 : 8, height: 8)
                    .frame(width: 28, height: 8)
                    .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.8), value: currentStep)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Setup progress")
        .accessibilityValue(
            SetupWizardNavigationPolicy.stepIndicatorAccessibilityValue(
                currentStep: currentStep,
                totalSteps: totalSteps
            )
        )
        .accessibilityHint("The highlighted capsule shows your current setup step.")
    }
}

// MARK: - Feature Highlight Card

private struct WizardFeatureHighlight: Identifiable {
    let id = UUID()
    let icon: String
    let title: String
    let subtitle: String
    let visionOSOnly: Bool

    static var allFeatures: [WizardFeatureHighlight] {
        var features = [
            WizardFeatureHighlight(
                icon: "play.circle.fill",
                title: "Stream Anywhere",
                subtitle: "Access your media library from any debrid service",
                visionOSOnly: false
            ),
            WizardFeatureHighlight(
                icon: "sparkles",
                title: "Smart Discovery",
                subtitle: "Find new content with intelligent recommendations",
                visionOSOnly: false
            ),
            WizardFeatureHighlight(
                icon: "clock.arrow.circlepath",
                title: "Track Progress",
                subtitle: "Automatically save and sync your watch history",
                visionOSOnly: false
            ),
        ]

        #if os(visionOS)
        features.insert(
            WizardFeatureHighlight(
                icon: "mountain.2",
                title: "Immersive Cinema",
                subtitle: "Watch in stunning immersive environments",
                visionOSOnly: true
            ),
            at: 1
        )
        #endif

        return features
    }
}

private struct FeatureHighlightCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let feature: WizardFeatureHighlight
    @State private var appeared = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: feature.icon)
                .font(.system(size: 22))
                .foregroundStyle(LinearGradient.vpAccent)
                .frame(width: 40, height: 40)
                .background(Color.vpRed.opacity(0.12), in: VPPillShape())
                .overlay {
                    VPPillShape()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.vpRed.opacity(0.3), Color.vpRed.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(feature.title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(feature.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
        #if os(visionOS)
        .hoverEffect(.lift)
        #endif
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 12)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.1)) {
                    appeared = true
                }
            }
        }
    }
}

// MARK: - Wizard Preference Row

private struct WizardPreferenceRow<Control: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let icon: String
    let title: String
    var subtitle: String? = nil
    var wrapsHelp = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        let layout = wrapsHelp && dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            : AnyLayout(HStackLayout(spacing: 14))
        layout {
            description
            if !wrapsHelp || !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 4)
            }
            control()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
    }

    private var description: some View {
        HStack(alignment: wrapsHelp ? .top : .center, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LinearGradient.vpAccent)
                .frame(width: 34, height: 34)
                .background(Color.vpRed.opacity(0.12), in: VPPillShape())
                .overlay {
                    VPPillShape()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.vpRed.opacity(0.3), Color.vpRed.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(wrapsHelp ? nil : 1)

                if let subtitle {
                    Text(subtitle)
                        .font(wrapsHelp ? .footnote : .system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(wrapsHelp ? nil : 1)
                        .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: wrapsHelp ? nil : 200, alignment: .leading)
        }
    }
}

// MARK: - Completion Content

private struct WizardCompletionContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selectedService: DebridServiceType
    let debridApiKey: String
    let omdbApiKey: String
    let tmdbApiKey: String
    let omdbPlan: MetadataProviderPlan
    let tmdbPlan: MetadataProviderPlan
    let selectedAIProvider: AIProviderOption
    let selectedQuality: VideoQuality
    let selectedSubtitleLanguage: SubtitleLanguageOption
    let selectedSourceFilterPreset: SourceFilterPreset
    let verifiedPlaybackDefaults: Bool
    let guestModeEnabled: Bool
    let seededIndexerSummary: String?
    var essentials: SetupEssentials? = nil
    var onAddMissing: (SetupEssentials.Missing) -> Void = { _ in }

    @State private var checkmarkScale: CGFloat = 0
    @State private var glowOpacity: Double = 0
    @State private var pulseScale: CGFloat = 1.0
    @State private var summaryOpacity: Double = 0

    private var completeMark: some View {
        ZStack {
            // Pulse glow ring
            Circle()
                .fill(Color.vpRed.opacity(0.08 * glowOpacity))
                .frame(width: 140, height: 140)
                .scaleEffect(pulseScale)

            // Glow backdrop
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.green.opacity(0.2 * glowOpacity),
                            Color.clear,
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 60
                    )
                )
                .frame(width: 120, height: 120)

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(LinearGradient(
                        colors: [Color.green, Color.green.opacity(0.8)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                .scaleEffect(checkmarkScale)
                .shadow(color: Color.green.opacity(0.3), radius: 16, y: 4)
                .accessibilityLabel("Set up")
        }
        .opacity(essentials == nil ? 0 : 1)
    }

    var body: some View {
        let missing = essentials?.missing ?? []
        let complete = missing.isEmpty
        return VStack(spacing: complete ? 20 : 14) {
            if complete {
                completeMark
            } else {
                // A small inline mark so the missing items and their buttons sit at the top
                // (acceptance Turn Y: they were below the fold even at the standard size).
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .vpScaledFont(26)
                        .foregroundStyle(VPColor.warning)
                        .accessibilityLabel("Setup incomplete")
                    Text("Almost there")
                        .vpScaledFont(28, weight: .bold)
                }
                .opacity(essentials == nil ? 0 : 1)

                VStack(spacing: 8) {
                    ForEach(missing, id: \.self) { item in
                        SetupMissingEssentialRow(missing: item) { onAddMissing(item) }
                    }
                }
                .frame(maxWidth: SetupMissingEssentialRow.maxWidth)
            }

            if complete {
                Text("You're All Set!")
                    .vpScaledFont(28, weight: .bold)
                    .opacity(essentials == nil ? 0 : 1)
            }

            // Summary
            VStack(spacing: 8) {
                ForEach(
                    SetupWizardValidationPolicy.completionSummaryRows(
                        selectedService: selectedService,
                        debridApiKey: debridApiKey,
                        omdbApiKey: omdbApiKey,
                        tmdbApiKey: tmdbApiKey,
                        omdbPlan: omdbPlan,
                        tmdbPlan: tmdbPlan,
                        selectedAIProvider: selectedAIProvider,
                        selectedQuality: selectedQuality,
                        selectedSubtitleLanguage: selectedSubtitleLanguage,
                        selectedSourceFilterPreset: selectedSourceFilterPreset,
                        verifiedPlaybackDefaults: verifiedPlaybackDefaults,
                        guestModeEnabled: guestModeEnabled
                    ),
                    id: \.text
                ) { row in
                    WizardSummaryRow(icon: row.icon, text: row.text)
                }

                if let seededIndexerSummary {
                    WizardSummaryRow(icon: "magnifyingglass", text: seededIndexerSummary)
                }
            }
            .opacity(summaryOpacity)
            .frame(maxWidth: 420)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 8)
        .onAppear {
            if reduceMotion {
                checkmarkScale = 1.0
                glowOpacity = 1.0
                summaryOpacity = 1.0
            } else {
                withAnimation(.spring(response: 0.6, dampingFraction: 0.6).delay(0.15)) {
                    checkmarkScale = 1.0
                }
                withAnimation(.easeOut(duration: 0.8).delay(0.3)) {
                    glowOpacity = 1.0
                }
                withAnimation(.easeOut(duration: 0.5).delay(0.5)) {
                    summaryOpacity = 1.0
                }
                withAnimation(
                    .easeInOut(duration: 2.0)
                    .repeatForever(autoreverses: true)
                    .delay(0.8)
                ) {
                    pulseScale = 1.15
                }
            }
        }
    }
}

/// A two-way plan choice as the app's chips: the chosen one plum (`.selected`), not the
/// system segmented control's white segment (journey J48).
struct SetupPlanChoice: View {
    let label: String
    @Binding var selection: MetadataProviderPlan
    let options: [(String, MetadataProviderPlan)]

    var body: some View {
        HStack(spacing: VPSpace.tight) {
            ForEach(options, id: \.1) { title, plan in
                let chosen = selection == plan
                Button(title) { selection = plan }
                    .buttonStyle(VPButtonStyle(kind: chosen ? .selected : .secondary))
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// The two essentials, as saved when setup ends (journey J40).
struct SetupEssentials: Equatable {
    enum Missing: Hashable, CaseIterable {
        case catalog, debrid
        var step: Int { self == .catalog ? SetupWizardStepIndex.catalog : SetupWizardStepIndex.debrid }
        var text: String {
            self == .catalog ? "No movie and TV catalog yet: browsing and search stay off"
                : "No debrid account yet: streaming stays off"
        }
        var action: String { self == .catalog ? "Add Catalog Key" : "Add Debrid Account" }
    }
    let hasCatalog: Bool
    let hasDebrid: Bool
    var missing: [Missing] { (hasCatalog ? [] : [.catalog]) + (hasDebrid ? [] : [.debrid]) }
}

struct SetupMissingEssentialRow: View {
    /// Wide enough for the sentence and its button side by side at the standard size, so both
    /// missing items and the saved rows fit the 640-point sheet without scrolling (Turn Y).
    static let maxWidth: CGFloat = 540

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let missing: SetupEssentials.Missing
    let add: () -> Void

    var body: some View {
        let stacks = dynamicTypeSize.isAccessibilitySize
        (stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))) {
            Label {
                Text(missing.text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.circle").foregroundStyle(VPColor.warning)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(missing.action, action: add)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .fixedSize()
                .accessibilityHint("Goes back to that setup step.")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
    }
}

// MARK: - Summary Row

struct WizardSummaryRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(LinearGradient.vpAccent)
                .frame(width: 20)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
        }
    }
}

// MARK: - Accent Button

/// The wizard's main action in the app's standard primary style (J9), the
/// same surface as "Connect Catalog" and "Browse Titles".
struct WizardAccentButton: View {
    let title: String
    let icon: String
    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .disabled(isDisabled || isLoading)
        .accessibilityLabel(title)
    }
}

// MARK: - Subtitle Language Option

enum SubtitleLanguageOption: String, CaseIterable, Identifiable, Sendable {
    case none = "none"
    case english = "eng"
    case spanish = "spa"
    case french = "fre"
    case german = "ger"
    case portuguese = "por"
    case japanese = "jpn"
    case korean = "kor"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "None"
        case .english: return "English"
        case .spanish: return "Spanish"
        case .french: return "French"
        case .german: return "German"
        case .portuguese: return "Portuguese"
        case .japanese: return "Japanese"
        case .korean: return "Korean"
        }
    }
}

enum SetupWizardErrorPresentationPolicy {
    static func displayMessage(for error: Error) -> String {
        IndexerLogSanitizer.displayMessage(for: error)
    }
}

enum SetupWizardValidationPolicy {
    struct SummaryRow: Equatable, Sendable {
        let icon: String
        let text: String
    }

    static let requiredMetadataKeyMessage = "Enter a TMDB API key to continue. An OMDb key alone also works."
    static let metadataSkipNote = "Browsing and search stay off until a key is added. Saved videos play without one."
    /// Links in the wizard are full targets, not caption-high text.
    static let linkTargetHeight: CGFloat = 44

    /// The metadata step skips (and says so) while no catalogue key is typed;
    /// any key makes it Continue, which saves as before.
    static func metadataStepSkips(omdbApiKey: String, tmdbApiKey: String) -> Bool {
        !canContinueFromMetadataStep(omdbApiKey: trimmedValue(omdbApiKey), tmdbApiKey: trimmedValue(tmdbApiKey))
    }

    /// Same rule as `MetadataProviderConfiguration.isConfigured`.
    static func canContinueFromMetadataStep(omdbApiKey: String, tmdbApiKey: String) -> Bool {
        MetadataProviderConfiguration(omdbApiKey: omdbApiKey, tmdbApiKey: tmdbApiKey).isConfigured
    }

    static func trimmedValue(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func continueButtonTitle(currentStep: Int, debridApiKey: String) -> String {
        currentStep == SetupWizardStepIndex.debrid && trimmedValue(debridApiKey).isEmpty ? "Skip for Now" : "Continue"
    }

    static func continueButtonIcon(currentStep: Int, debridApiKey: String) -> String {
        currentStep == SetupWizardStepIndex.debrid && trimmedValue(debridApiKey).isEmpty ? "forward" : "arrow.forward"
    }

    static func settingsKey(for provider: AIProviderOption) -> String? {
        switch provider {
        case .openAI: SettingsKeys.openAIApiKey
        case .anthropic: SettingsKeys.anthropicApiKey
        case .gemini: SettingsKeys.geminiApiKey
        case .openRouter: SettingsKeys.openRouterApiKey
        case .none: nil
        }
    }

    static func shouldSaveAIKey(provider: AIProviderOption, apiKey: String) -> Bool {
        provider != .none && !trimmedValue(apiKey).isEmpty
    }

    static func storedSubtitleLanguageValue(_ language: SubtitleLanguageOption) -> String? {
        language == .none ? nil : language.rawValue
    }

    static func completionSummaryRows(
        selectedService: DebridServiceType,
        debridApiKey: String,
        omdbApiKey: String,
        tmdbApiKey: String = "",
        omdbPlan: MetadataProviderPlan = .free,
        tmdbPlan: MetadataProviderPlan = .free,
        selectedAIProvider: AIProviderOption,
        selectedQuality: VideoQuality,
        selectedSubtitleLanguage: SubtitleLanguageOption,
        selectedSourceFilterPreset: SourceFilterPreset = .balanced,
        verifiedPlaybackDefaults: Bool = true,
        guestModeEnabled: Bool = false
    ) -> [SummaryRow] {
        var rows: [SummaryRow] = []
        if !trimmedValue(debridApiKey).isEmpty {
            rows.append(SummaryRow(icon: "link", text: "\(selectedService.displayName) connected"))
        }
        let hasOMDb = !trimmedValue(omdbApiKey).isEmpty
        let hasTMDb = !trimmedValue(tmdbApiKey).isEmpty
        if hasOMDb || hasTMDb {
            let providerText = MetadataProviderConfiguration(omdbApiKey: omdbApiKey, tmdbApiKey: tmdbApiKey).providerSummary
            rows.append(SummaryRow(icon: "film", text: "\(providerText) metadata configured"))
            if hasOMDb && omdbPlan.usesPaidResources {
                rows.append(SummaryRow(icon: "photo.on.rectangle.angled", text: "OMDb paid artwork enabled"))
            }
            if hasTMDb && tmdbPlan.usesPaidResources {
                rows.append(SummaryRow(icon: "photo.stack", text: "TMDB expanded images enabled"))
            }
        }
        if selectedAIProvider != .none {
            rows.append(SummaryRow(icon: "brain", text: "\(selectedAIProvider.displayName) AI enabled"))
        }
        if verifiedPlaybackDefaults {
            rows.append(SummaryRow(icon: "4k.tv", text: selectedQuality == .unknown
                                   ? "Automatic quality" : "Quality set to \(selectedQuality.rawValue)"))
            rows.append(SummaryRow(icon: "line.3.horizontal.decrease.circle", text: "\(selectedSourceFilterPreset.displayName) source filters"))
            if selectedSubtitleLanguage != .none {
                rows.append(SummaryRow(icon: "captions.bubble", text: "\(selectedSubtitleLanguage.displayName) subtitles"))
            }
        } else {
            rows.append(SummaryRow(icon: "slider.horizontal.3", text: "Existing playback defaults kept"))
        }
        if guestModeEnabled {
            rows.append(SummaryRow(icon: "person.crop.circle.badge.clock", text: "Guest Mode enabled"))
        }
        return rows
    }
}

enum SetupWizardNavigationPolicy {
    static func clampedStep(_ requestedStep: Int, totalSteps: Int) -> Int {
        guard totalSteps > 0 else { return 0 }
        return min(max(requestedStep, 0), totalSteps - 1)
    }

    /// Every step after the welcome page, the last one included: a summary that says
    /// "1080p" is where a user notices a wrong choice (journey J58).
    static func showsBackButton(currentStep: Int, totalSteps: Int) -> Bool {
        currentStep > 0 && currentStep <= totalSteps - 1
    }

    static func showsContinueButton(currentStep: Int, totalSteps: Int) -> Bool {
        currentStep > 0 && currentStep < totalSteps - 1
    }

    static func showsStartExploringButton(currentStep: Int, totalSteps: Int) -> Bool {
        totalSteps > 0 && currentStep == totalSteps - 1
    }

    static func stepIndicatorAccessibilityValue(currentStep: Int, totalSteps: Int) -> String {
        let displayedTotal = max(totalSteps, 1)
        let displayedStep = clampedStep(currentStep, totalSteps: displayedTotal) + 1
        return "Step \(displayedStep) of \(displayedTotal)"
    }
}

enum SetupWizardTransitionPolicy {
    struct StepTransition: Equatable, Sendable {
        let targetStep: Int
        let shouldUpdate: Bool
        let shouldAnimate: Bool
    }

    static func transition(
        currentStep: Int,
        requestedStep: Int,
        totalSteps: Int,
        reduceMotion: Bool
    ) -> StepTransition {
        let targetStep = SetupWizardNavigationPolicy.clampedStep(requestedStep, totalSteps: totalSteps)
        let shouldUpdate = targetStep != currentStep
        return StepTransition(
            targetStep: targetStep,
            shouldUpdate: shouldUpdate,
            shouldAnimate: shouldUpdate && !reduceMotion
        )
    }

    static func advancedTransition(
        currentStep: Int,
        totalSteps: Int,
        reduceMotion: Bool
    ) -> StepTransition {
        transition(
            currentStep: currentStep,
            requestedStep: currentStep + 1,
            totalSteps: totalSteps,
            reduceMotion: reduceMotion
        )
    }
}

enum SetupWizardQAAutoAdvancePolicy {
    struct Defaults: Equatable, Sendable {
        let omdbApiKey: String
        let tmdbApiKey: String
        let selectedQuality: VideoQuality
        let selectedSubtitleLanguage: SubtitleLanguageOption
    }

    static func shouldStartAutoAdvance(isEnabled: Bool, didRun: Bool) -> Bool {
        isEnabled && !didRun
    }

    static func shouldContinueAutoAdvance(currentStep: Int, totalSteps: Int) -> Bool {
        currentStep > 0 && currentStep < totalSteps - 1
    }

    static func shouldDismissAfterAutoAdvance(currentStep: Int, totalSteps: Int) -> Bool {
        totalSteps > 0 && currentStep == totalSteps - 1
    }

    static func appliedDefaults(
        omdbApiKey: String,
        tmdbApiKey: String,
        selectedQuality: VideoQuality,
        selectedSubtitleLanguage: SubtitleLanguageOption,
        overrideOMDbApiKey: String?,
        overrideTMDbApiKey: String?,
        overridePreferredQuality: VideoQuality?,
        overrideSubtitleLanguage: SubtitleLanguageOption?
    ) -> Defaults {
        Defaults(
            omdbApiKey: overrideOMDbApiKey ?? omdbApiKey,
            tmdbApiKey: overrideTMDbApiKey ?? tmdbApiKey,
            selectedQuality: overridePreferredQuality ?? selectedQuality,
            selectedSubtitleLanguage: overrideSubtitleLanguage ?? selectedSubtitleLanguage
        )
    }
}

enum SetupWizardPersistencePolicy {
    struct AIKeyWrite: Equatable, Sendable {
        let settingsKey: String
        let apiKey: String
    }

    struct MetadataSavePlan: Equatable, Sendable {
        let omdbApiKey: String
        let tmdbApiKey: String
        let omdbPlanRawValue: String
        let tmdbPlanRawValue: String
        let defaultAIProviderRawValue: String?
        let aiKeyWrite: AIKeyWrite?
    }

    enum MetadataDecision: Equatable, Sendable {
        case invalid(message: String)
        case save(MetadataSavePlan)
    }

    struct SavedMetadataKeys: Equatable, Sendable {
        var omdb: String?
        var tmdb: String?
        var omdbPlan: MetadataProviderPlan?
        var tmdbPlan: MetadataProviderPlan?
        var unread: Set<String> = []
    }

    static let metadataKeys: Set<String> = [
        SettingsKeys.omdbApiKey, SettingsKeys.tmdbApiKey, SettingsKeys.omdbProviderPlan, SettingsKeys.tmdbProviderPlan
    ]

    static func savedMetadataKeys(in settings: SettingsManager) async -> SavedMetadataKeys {
        var saved = SavedMetadataKeys()
        do { saved.omdb = try await settings.getValue(forKey: SettingsKeys.omdbApiKey) }
        catch { saved.unread.insert(SettingsKeys.omdbApiKey) }
        do { saved.tmdb = try await settings.getValue(forKey: SettingsKeys.tmdbApiKey) }
        catch { saved.unread.insert(SettingsKeys.tmdbApiKey) }
        do { saved.omdbPlan = try await settings.getValue(forKey: SettingsKeys.omdbProviderPlan).flatMap(MetadataProviderPlan.init(rawValue:)) }
        catch { saved.unread.insert(SettingsKeys.omdbProviderPlan) }
        do { saved.tmdbPlan = try await settings.getValue(forKey: SettingsKeys.tmdbProviderPlan).flatMap(MetadataProviderPlan.init(rawValue:)) }
        catch { saved.unread.insert(SettingsKeys.tmdbProviderPlan) }
        return saved
    }

    /// An empty field clears its key, and Free replaces a plan, unless the saved one was never shown because it was not read.
    static func saveMetadataKeys(_ plan: MetadataSavePlan, unread: Set<String>, to settings: SettingsManager) async throws {
        for (key, value) in [(SettingsKeys.omdbApiKey, plan.omdbApiKey), (SettingsKeys.tmdbApiKey, plan.tmdbApiKey)]
        where !value.isEmpty || !unread.contains(key) {
            try await settings.setValue(value, forKey: key)
        }
        for (key, value) in [(SettingsKeys.omdbProviderPlan, plan.omdbPlanRawValue), (SettingsKeys.tmdbProviderPlan, plan.tmdbPlanRawValue)]
        where value != MetadataProviderPlan.free.rawValue || !unread.contains(key) {
            try await settings.setValue(value, forKey: key)
        }
    }

    static func metadataSavePlan(
        omdbApiKey: String,
        tmdbApiKey: String = "",
        omdbPlan: MetadataProviderPlan = .free,
        tmdbPlan: MetadataProviderPlan = .free,
        selectedAIProvider: AIProviderOption,
        aiApiKey: String
    ) -> MetadataDecision {
        let normalizedOMDbKey = SetupWizardValidationPolicy.trimmedValue(omdbApiKey)
        let normalizedTMDbKey = SetupWizardValidationPolicy.trimmedValue(tmdbApiKey)
        guard SetupWizardValidationPolicy.canContinueFromMetadataStep(
            omdbApiKey: normalizedOMDbKey,
            tmdbApiKey: normalizedTMDbKey
        ) else {
            return .invalid(message: SetupWizardValidationPolicy.requiredMetadataKeyMessage)
        }

        let normalizedAIKey = SetupWizardValidationPolicy.trimmedValue(aiApiKey)
        let aiKeyWrite: AIKeyWrite?
        if SetupWizardValidationPolicy.shouldSaveAIKey(provider: selectedAIProvider, apiKey: normalizedAIKey),
           let settingsKey = SetupWizardValidationPolicy.settingsKey(for: selectedAIProvider) {
            aiKeyWrite = AIKeyWrite(settingsKey: settingsKey, apiKey: normalizedAIKey)
        } else {
            aiKeyWrite = nil
        }

        return .save(
            MetadataSavePlan(
                omdbApiKey: normalizedOMDbKey,
                tmdbApiKey: normalizedTMDbKey,
                omdbPlanRawValue: omdbPlan.rawValue,
                tmdbPlanRawValue: tmdbPlan.rawValue,
                defaultAIProviderRawValue: selectedAIProvider == .none ? nil : selectedAIProvider.rawValue,
                aiKeyWrite: aiKeyWrite
            )
        )
    }

    struct SkippedAIWrite: Equatable, Sendable {
        let providerRawValue: String
        let aiKeyWrite: AIKeyWrite?
    }

    /// Skipping the catalogue keys still keeps an AI provider the user chose on the same step.
    static func skippedMetadataAIWrite(selectedAIProvider: AIProviderOption, aiApiKey: String) -> SkippedAIWrite? {
        guard selectedAIProvider != .none else { return nil }
        let key = SetupWizardValidationPolicy.trimmedValue(aiApiKey)
        let write = SetupWizardValidationPolicy.shouldSaveAIKey(provider: selectedAIProvider, apiKey: key)
            ? SetupWizardValidationPolicy.settingsKey(for: selectedAIProvider).map { AIKeyWrite(settingsKey: $0, apiKey: key) }
            : nil
        return SkippedAIWrite(providerRawValue: selectedAIProvider.rawValue, aiKeyWrite: write)
    }

    static func playbackEdits(
        saved: SetupPlaybackDefaults?,
        selectedQuality: VideoQuality,
        selectedSubtitleLanguage: SubtitleLanguageOption,
        selectedSourceFilterPreset: SourceFilterPreset = .balanced
    ) -> SetupPlaybackDefaults.Edits {
        saved?.edits(quality: selectedQuality, sourcePreset: selectedSourceFilterPreset,
            subtitleLanguage: SetupWizardValidationPolicy.storedSubtitleLanguageValue(selectedSubtitleLanguage)) ?? .init()
    }
}

// MARK: - Provider Credential Binding

/// Provider credentials are separate trust-boundary capabilities. A draft entered
/// for one provider must never be silently reclassified as another provider's key.
enum SetupWizardCredentialBindingPolicy {
    static func credentialAfterProviderChange<Provider: Equatable>(
        _ credential: String,
        from previousProvider: Provider,
        to nextProvider: Provider
    ) -> String {
        previousProvider == nextProvider ? credential : ""
    }
}

// MARK: - Setup Wizard Step Policy

/// Pure decision for the debrid step of the setup wizard, extracted so the
/// skip/validate/block branching is unit-testable without async or I/O.
enum SetupWizardStepPolicy {
    enum StepDecision: Equatable, Sendable {
        /// Empty key — allow continuing without a debrid service.
        case skip
        /// Plausible key — proceed to a live `validateToken()` check.
        case validate
        /// Format check failed — surface `message` and do not advance.
        case blockFormat(message: String)
    }

    /// Decides what the wizard should do on the debrid step given the offline
    /// format-check result and whether the (normalized) token is empty.
    ///
    /// An empty token always means `.skip`, even if the format check would have
    /// returned `.empty`, so the caller has a single unambiguous signal.
    static func debridStepOutcome(
        formatResult: DebridKeyValidationPolicy.FormatResult,
        tokenIsEmpty: Bool
    ) -> StepDecision {
        if tokenIsEmpty {
            return .skip
        }

        switch formatResult {
        case .empty:
            return .skip
        case .malformed(let reason):
            return .blockFormat(message: reason)
        case .plausible:
            return .validate
        }
    }
}

// MARK: - Setup Wizard Indexer Seeding Policy

/// Pure decision for seeding default search providers (indexers) at the end of
/// onboarding. Reuses `IndexerDefaultRanking` so the ranking/canonicalization
/// stays in one place.
enum SetupWizardIndexerSeedingPolicy {
    /// Returns the configs that should be persisted when onboarding completes.
    ///
    /// - When no indexer configs exist yet, returns the full default set
    ///   (`IndexerDefaultRanking.defaultConfigs()`).
    /// - When configs already exist, returns `nil` (no-op) so we never disturb
    ///   a user who has already customized their providers.
    static func seedPlan(existingConfigs: [IndexerConfig]) -> [IndexerConfig]? {
        guard existingConfigs.isEmpty else {
            return nil
        }
        return IndexerDefaultRanking.addingMissingDefaults(to: [])
    }

    /// One-line completion summary of the seeded providers (active ones first),
    /// e.g. "Search providers ready: Stremio Torrentio, YTS, APiBay".
    static func completionSummary(for configs: [IndexerConfig]) -> String? {
        let activeNames = configs
            .filter(\.isActive)
            .sorted { $0.priority < $1.priority }
            .map(\.name)
        guard !activeNames.isEmpty else { return nil }
        return "Search providers ready: \(activeNames.joined(separator: ", "))"
    }
}

// MARK: - AI Provider Option

enum AIProviderOption: String, CaseIterable, Identifiable, Sendable {
    case none = "none"
    case openAI = "openai"
    case anthropic = "anthropic"
    case gemini = "gemini"
    case openRouter = "openrouter"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "None"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Gemini"
        case .openRouter: return "OpenRouter"
        }
    }
}

/// Center a short step and scroll a tall one. Without this, a step taller than
/// the sheet pushed Exit, Back and Continue past its edges.
struct SetupWizardStepScroll<Step: View>: View {
    @ViewBuilder let step: () -> Step
    @State private var moreBelow = false

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
            ScrollView {
                step().frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    .environment(\.setupStepReveal, SetupStepReveal { id in
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .bottom) }
                    })
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.visible)
            .onScrollGeometryChange(for: Bool.self) { scroll in
                SetupWizardScrollFadePolicy.showsLowerFade(contentHeight: scroll.contentSize.height,
                    visibleHeight: scroll.containerSize.height, offset: scroll.contentOffset.y + scroll.contentInsets.top)
            } action: { _, more in
                moreBelow = more
            }
            .mask {
                VStack(spacing: 0) {
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: moreBelow ? SetupWizardScrollFadePolicy.fadeHeight : 0)
                }
            }
            }
        }
    }
}

/// A step taller than the sheet fades out at its lower edge while more is below.
enum SetupWizardScrollFadePolicy {
    static let fadeHeight: CGFloat = 44
    /// How far the fade reaches up into a step: its height less the 16 pt between the step's
    /// lower edge and the buttons. A resting step keeps this much clear under its last row.
    static let restClearance: CGFloat = 28
    /// Padding left below the last row is not more content (journey J40).
    static let remainderTolerance: CGFloat = 16

    static func showsLowerFade(contentHeight: CGFloat, visibleHeight: CGFloat, offset: CGFloat) -> Bool {
        guard contentHeight.isFinite, visibleHeight.isFinite, offset.isFinite, visibleHeight > 0 else { return false }
        return contentHeight - (offset + visibleHeight) > remainderTolerance
    }
}

/// The wizard's step order (journey J55: the catalogue before the streaming account).
enum SetupWizardStepIndex {
    static let welcome = 0
    static let catalog = 1
    static let debrid = 2
    static let preferences = 3
    static let complete = 4
}

/// The words the wizard shares with Home, Search and Calendar (journey J55).
enum SetupWizardCopy {
    static let catalogTitle = "Movie and TV catalog"
    static let catalogReason = "A TMDB key lets you browse, search and open movies and TV shows."
    /// The button on Home, Search and Calendar that leads to the catalogue's setup.
    static let connectCatalog = "Connect Catalog"
}

/// Scrolls the step to show a view by id (set by SetupWizardStepScroll).
struct SetupStepReveal {
    let action: @MainActor (String) -> Void
}

extension EnvironmentValues {
    @Entry var setupStepReveal = SetupStepReveal { _ in }
}

/// A disclosure on a wizard step that, when opened, scrolls the step so its whole content is
/// in view above the fixed buttons (journey J54: the explanation opened under them).
struct SetupRevealingDisclosure<Content: View, Label: View>: View {
    let id: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label
    @Environment(\.setupStepReveal) private var reveal

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded, content: content, label: label)
            .id(id)
            .onChange(of: isExpanded) { _, open in
                guard open else { return }
                Task { @MainActor in
                    // Once the opened content has its size.
                    try? await Task.sleep(for: .milliseconds(120))
                    reveal.action(id)
                }
            }
    }
}
