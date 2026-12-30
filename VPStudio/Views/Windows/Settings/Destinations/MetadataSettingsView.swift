import SwiftUI
import UniformTypeIdentifiers

// MARK: - Metadata Settings Policy

enum MetadataSettingsPolicy {
    static let savedMessage = "Movie and TV catalog keys saved."
    static let removedMessage = "Movie and TV catalog keys removed."
    static let missingKeyMessage = "Enter a TMDB key, an OMDb key, or both before testing."

    /// An optional key is not something the page is waiting for.
    static func missingKeyStatus(isOptional: Bool) -> String {
        isOptional ? "No key saved (optional)" : "Add an API key to continue"
    }
    static let validationFailureFallbackMessage = "Metadata validation failed."
    static let validationProbeIMDbID = "tt0111161"
    static let omdbAPIKeyURL = URL(string: "https://www.omdbapi.com/apikey.aspx")!
    static let tmdbAPIKeyURL = URL(string: "https://www.themoviedb.org/settings/api")!
    static let formRowBackground = Color.black.opacity(0.72)
    static let supportingTextColor = Color.white.opacity(0.96)
    static let formSurfaceCornerRadius: CGFloat = 28
    static let formFooterCornerRadius: CGFloat = 22
    static let formSurfaceHorizontalPadding: CGFloat = 20
    static let formSurfaceVerticalPadding: CGFloat = 8
    static let formSectionSpacing: CGFloat = 16
    static let formSurfaceStroke = Color.white.opacity(0.08)
    static let formDividerFill = Color.white.opacity(0.12)
    static let providerCardSpacing: CGFloat = 10
    static let providerCardContentSpacing: CGFloat = 14
    static let providerCardVerticalPadding: CGFloat = 14
    static let providerCardHorizontalPadding: CGFloat = 14
    static let formBottomContentPadding: CGFloat = 12
    static let apiKeyFieldMinHeight: CGFloat = 46
    static let apiKeyFieldCornerRadius: CGFloat = 10
    static let planOptionMinHeight: CGFloat = 48
    static let footerActionMinWidth: CGFloat = 142
    static let footerActionMinHeight: CGFloat = 48
    static let footerActionCornerRadius: CGFloat = 10
    static let apiKeyFieldFill = Color.white.opacity(0.08)
    static let apiKeyFieldStroke = Color.white.opacity(0.16)
    static let selectedPlanFill = VPColor.info.opacity(0.14)
    static let selectedPlanStroke = Color.white.opacity(0.22)
    static let selectedPlanShadow = Color.clear
    static let unselectedPlanFill = Color.white.opacity(0.08)
    static let unselectedPlanStroke = Color.white.opacity(0.14)

    struct APIKeyState: Equatable {
        let visibleValue: String
        let baselineValue: String
        let isSaved: Bool
    }

    struct SavePresentation: Equatable {
        let visibleValue: String
        let baselineValue: String
        let isSaved: Bool
        let noticeMessage: String
        let noticeTone: SettingsInlineNotice.Tone

        var notice: SettingsInlineNotice {
            switch noticeTone {
            case .success:
                return .success(noticeMessage)
            case .info:
                return .info(noticeMessage)
            case .warning:
                return .warning(noticeMessage)
            }
        }
    }

    static func normalizedAPIKey(_ value: String) -> String? {
        SettingsInputValidation.normalizedSecret(value)
    }

    static func hasUnsavedAPIKeyChange(current: String, baseline: String) -> Bool {
        SettingsInputValidation.hasUnsavedSecretChange(current: current, initial: baseline)
    }

    enum ProviderSetupStatus: Equatable {
        case needsKey, unsaved, saved
    }

    static func providerSetupStatus(currentKey: String, baselineKey: String, hasUnsavedPlanChange: Bool) -> ProviderSetupStatus {
        if hasUnsavedAPIKeyChange(current: currentKey, baseline: baselineKey) || hasUnsavedPlanChange { return .unsaved }
        return normalizedAPIKey(baselineKey) == nil ? .needsKey : .saved
    }

    static func hasUnsavedAPIKeyChange(
        currentOMDb: String,
        baselineOMDb: String,
        currentTMDb: String,
        baselineTMDb: String
    ) -> Bool {
        hasUnsavedAPIKeyChange(current: currentOMDb, baseline: baselineOMDb)
            || hasUnsavedAPIKeyChange(current: currentTMDb, baseline: baselineTMDb)
    }

    static func hasUnsavedPlanChange(current: MetadataProviderPlan, baseline: MetadataProviderPlan) -> Bool {
        current != baseline
    }

    static func hasUnsavedConfigurationChange(
        currentOMDb: String,
        baselineOMDb: String,
        currentOMDbPlan: MetadataProviderPlan,
        baselineOMDbPlan: MetadataProviderPlan,
        currentTMDb: String,
        baselineTMDb: String,
        currentTMDbPlan: MetadataProviderPlan,
        baselineTMDbPlan: MetadataProviderPlan
    ) -> Bool {
        hasUnsavedAPIKeyChange(
            currentOMDb: currentOMDb,
            baselineOMDb: baselineOMDb,
            currentTMDb: currentTMDb,
            baselineTMDb: baselineTMDb
        )
        || hasUnsavedPlanChange(current: currentOMDbPlan, baseline: baselineOMDbPlan)
        || hasUnsavedPlanChange(current: currentTMDbPlan, baseline: baselineTMDbPlan)
    }

    static func shouldInvalidateSavedState(newValue: String, baseline: String) -> Bool {
        hasUnsavedAPIKeyChange(current: newValue, baseline: baseline)
    }

    static func shouldInvalidateSavedState(newPlan: MetadataProviderPlan, baseline: MetadataProviderPlan) -> Bool {
        hasUnsavedPlanChange(current: newPlan, baseline: baseline)
    }

    static func omdbPlanDescription(for plan: MetadataProviderPlan) -> String {
        switch plan {
        case .free:
            return "Uses OMDb's normal data responses and poster URLs. The separate OMDb Poster API is patron-only."
        case .paid:
            return "Uses documented OMDb title data and poster URLs. VPStudio does not assume undocumented backdrop or banner fields, does not embed API keys in artwork URLs, and does not enable direct patron Poster API integration."
        }
    }

    static func tmdbPlanDescription(for plan: MetadataProviderPlan) -> String {
        switch plan {
        case .free:
            return "Uses TMDB's standard title, season and image responses."
        case .paid:
            return "Also asks TMDB for its full image sets so VPStudio can pick the best-rated poster and backdrop."
        }
    }

    static func providerPrecedenceMessage(for configuration: MetadataProviderConfiguration) -> String {
        switch MetadataProviderFactory.mode(for: configuration) {
        case .unconfigured:
            return "Add a TMDB key to browse, search and open movies and TV shows. OMDb is optional: it adds IMDb, Rotten Tomatoes and Metacritic ratings."
        case .omdbOnly:
            return "OMDb powers IMDb lookup, ratings, search, and sync identity. Add a TMDB key for Home rows, genres, seasons with episode pictures, cast, and services."
        case .tmdbOnly:
            return "TMDB powers Home, Search, title pages, seasons, cast and services. OMDb is optional: add it for IMDb, Rotten Tomatoes and Metacritic ratings."
        case .dualProviderOMDbPaidArtwork:
            return "OMDb leads title details and ratings. TMDB powers Home, genres, seasons, cast, services, and release-date and language filters."
        case .dualProviderOMDbArtwork:
            return "OMDb leads title details, ratings, and sync identity. TMDB powers Home, genres, seasons, cast, services, and release-date and language filters."
        }
    }

    static func loadedState(for persistedValue: String?) -> APIKeyState {
        let value = normalizedAPIKey(persistedValue ?? "") ?? ""
        return APIKeyState(
            visibleValue: value,
            baselineValue: value,
            isSaved: !value.isEmpty
        )
    }

    static func savePresentation(for normalizedAPIKey: String?) -> SavePresentation {
        let value = normalizedAPIKey ?? ""
        return SavePresentation(
            visibleValue: value,
            baselineValue: value,
            isSaved: !value.isEmpty,
            noticeMessage: value.isEmpty ? removedMessage : savedMessage,
            noticeTone: .success
        )
    }

    static func saveNotice(for configuration: MetadataProviderConfiguration) -> SettingsInlineNotice {
        configuration.isConfigured ? .success(savedMessage) : .success(removedMessage)
    }

    static var missingAPIKeyNotice: SettingsInlineNotice {
        .warning(missingKeyMessage)
    }

    static func validationSuccessMessage(providerNames: [String]) -> String {
        "\(providerList(providerNames)) metadata is valid."
    }

    static func partialValidationWarningMessage(
        validProviderNames: [String],
        failedProviderNames: [String],
        failureDescription: String? = nil
    ) -> String {
        let baseMessage = "\(providerList(validProviderNames)) valid. \(providerList(failedProviderNames)) failed validation."
        let normalizedFailure = normalizedFailureDescription(failureDescription)

        if let normalizedFailure {
            // Failure text usually ends its own sentence ("Unauthorized request.").
            let stop = normalizedFailure.last.map { ".!?…".contains($0) } == true ? "" : "."
            return "\(baseMessage) \(normalizedFailure)\(stop) The valid provider will still be used."
        }
        return "\(baseMessage) The valid provider will still be used."
    }

    static func validationFailureDescription(for error: Error) -> String {
        IndexerLogSanitizer.displayMessage(for: error)
    }

    static func shouldSurfaceBlockingValidationError(validProviderCount: Int, failedProviderCount: Int) -> Bool {
        validProviderCount == 0 && failedProviderCount > 0
    }

    private static func normalizedFailureDescription(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "N/A" else { return nil }
        return trimmed
    }

    private static func providerList(_ names: [String]) -> String {
        names.joined(separator: " + ")
    }
}

@MainActor
struct MetadataCredentialValidationOutcome: Sendable {
    var validProviders: [String] = []
    var failedProviders: [(name: String, error: AppError)] = []
}

@MainActor
enum MetadataCredentialValidationRunner {
    typealias Probe = @MainActor (String, MetadataProviderPlan) async throws -> Void

    /// Runs each configured provider only while the owning Settings task is
    /// current. The check after every suspension prevents a delayed first
    /// provider from starting a second credentialed request after reset or
    /// navigation cancellation.
    static func validate(
        configuration: MetadataProviderConfiguration,
        shouldContinue: @MainActor () -> Bool,
        omdbProbe: Probe = { apiKey, plan in
            _ = try await omdbKeyCheckService(apiKey: apiKey, plan: plan)
                .getDetail(id: MetadataSettingsPolicy.validationProbeIMDbID, type: .movie)
        },
        tmdbProbe: Probe = { apiKey, plan in
            _ = try await tmdbKeyCheckService(apiKey: apiKey, plan: plan)
                .getDetail(id: MetadataSettingsPolicy.validationProbeIMDbID, type: .movie)
        }
    ) async -> MetadataCredentialValidationOutcome? {
        var outcome = MetadataCredentialValidationOutcome()

        if let omdbApiKey = configuration.omdbApiKey {
            guard shouldContinue(), !Task.isCancelled else { return nil }
            do {
                try await omdbProbe(omdbApiKey, configuration.omdbPlan)
                guard shouldContinue(), !Task.isCancelled else { return nil }
                outcome.validProviders.append("OMDb")
            } catch {
                guard shouldContinue(), !Task.isCancelled else { return nil }
                outcome.failedProviders.append(("OMDb", AppError(error)))
            }
        }

        if let tmdbApiKey = configuration.tmdbApiKey {
            guard shouldContinue(), !Task.isCancelled else { return nil }
            do {
                try await tmdbProbe(tmdbApiKey, configuration.tmdbPlan)
                guard shouldContinue(), !Task.isCancelled else { return nil }
                outcome.validProviders.append("TMDB")
            } catch {
                guard shouldContinue(), !Task.isCancelled else { return nil }
                outcome.failedProviders.append(("TMDB", AppError(error)))
            }
        }

        return outcome
    }

    /// The real services, except in a QA launch with an accepted loopback
    /// mock for the key check (`VPSTUDIO_QA_OMDB_BASE_URL`,
    /// `VPSTUDIO_QA_TMDB_BASE_URL`). Browsing never uses these overrides.
    static func omdbKeyCheckService(apiKey: String, plan: MetadataProviderPlan) -> OMDbService {
        #if DEBUG
        if let mock = QALoopbackServiceOverride.baseURL(for: .omdbKeyCheck) {
            return OMDbService(apiKey: apiKey, session: nil, qaMockBaseURL: mock)
        }
        #endif
        return OMDbService(apiKey: apiKey, includesPaidArtwork: plan.usesPaidResources)
    }

    static func tmdbKeyCheckService(apiKey: String, plan: MetadataProviderPlan) -> TMDBService {
        #if DEBUG
        if let mock = QALoopbackServiceOverride.baseURL(for: .tmdbKeyCheck) {
            return TMDBService(apiKey: apiKey, plan: plan, session: nil, qaMockBaseURL: mock)
        }
        #endif
        return TMDBService(apiKey: apiKey, plan: plan)
    }
}

// MARK: - Metadata Settings

struct MetadataSettingsSheet: View {
    let doneAccessibilityID: String
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            MetadataSettingsView()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done", action: onDone).buttonStyle(VPBarButtonStyle(isText: true))
                            .accessibilityIdentifier(doneAccessibilityID)
                    }
                }
        }
        .frame(idealWidth: 760, idealHeight: 660)
    }
}

struct MetadataSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var omdbApiKey = ""
    @State private var tmdbApiKey = ""
    @State private var omdbPlan: MetadataProviderPlan = .free
    @State private var tmdbPlan: MetadataProviderPlan = .free
    @State private var initialOMDbApiKey = ""
    @State private var initialTMDbApiKey = ""
    @State private var initialOMDbPlan: MetadataProviderPlan = .free
    @State private var initialTMDbPlan: MetadataProviderPlan = .free
    @State private var isSaved = false
    @State private var isTestingApiKey = false
    @State private var surfaceError: AppError?
    @State private var notice: SettingsInlineNotice?
    @State private var apiKeyTestTask: Task<Void, Never>?
    @State private var isLoading = false
    /// What the page has not read. Its field is empty without the saved value being gone.
    @State private var unread: Set<String>
    private let disablesAutomaticTasks: Bool

    init(
        initialOMDbApiKey: String = "",
        initialTMDbApiKey: String = "",
        initialOMDbPlan: MetadataProviderPlan = .free,
        initialTMDbPlan: MetadataProviderPlan = .free,
        initialBaselineOMDbApiKey: String? = nil,
        initialBaselineTMDbApiKey: String? = nil,
        initialBaselineOMDbPlan: MetadataProviderPlan? = nil,
        initialBaselineTMDbPlan: MetadataProviderPlan? = nil,
        initialIsSaved: Bool = false,
        initialIsTestingApiKey: Bool = false,
        initialSurfaceError: AppError? = nil,
        initialNotice: SettingsInlineNotice? = nil,
        disablesAutomaticTasks: Bool = false
    ) {
        _omdbApiKey = State(initialValue: initialOMDbApiKey)
        _tmdbApiKey = State(initialValue: initialTMDbApiKey)
        _omdbPlan = State(initialValue: initialOMDbPlan)
        _tmdbPlan = State(initialValue: initialTMDbPlan)
        _initialOMDbApiKey = State(initialValue: initialBaselineOMDbApiKey ?? initialOMDbApiKey)
        _initialTMDbApiKey = State(initialValue: initialBaselineTMDbApiKey ?? initialTMDbApiKey)
        _initialOMDbPlan = State(initialValue: initialBaselineOMDbPlan ?? initialOMDbPlan)
        _initialTMDbPlan = State(initialValue: initialBaselineTMDbPlan ?? initialTMDbPlan)
        _isSaved = State(initialValue: initialIsSaved)
        _isTestingApiKey = State(initialValue: initialIsTestingApiKey)
        _surfaceError = State(initialValue: initialSurfaceError)
        _notice = State(initialValue: initialNotice)
        _unread = State(initialValue: disablesAutomaticTasks ? [] : [
            SettingsKeys.omdbApiKey, SettingsKeys.tmdbApiKey, SettingsKeys.omdbProviderPlan, SettingsKeys.tmdbProviderPlan
        ])
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    var body: some View {
        // Cards stack naturally from the top of the page shell (no artificial full-height
        // stretch), so the provider panel no longer leaves a large void above a detached footer.
        VPPageShell(title: "", suppressesBackgroundMaterial: true) {
            if !disablesAutomaticTasks { CatalogLocaleSection() }
            // These panels are dark in every look, so their text stays light.
            metadataProviderPanel
                .modifier(VPCinematicAppearanceModifier())
        }
        // Save changes, Test API Key and the status stay in view in a bar fixed
        // at the bottom of the page or sheet; the content scrolls above it (journey J7, J15).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            metadataFooterPanel
                .modifier(VPCinematicAppearanceModifier())
                .padding(.horizontal, VPSpace.roomy)
                .padding(.vertical, VPSpace.snug)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial)
        }
        // The page's title sits on the bar beside Back, as on Trending Now (batch 5 item 4):
        // no empty band between the back button and an in-page heading.
        .modifier(VPNavigationTitleModifier(title: "Movie & TV Metadata"))
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            guard !disablesAutomaticTasks else { return }
            await loadMetadataConfiguration()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            cancelMetadataAPIKeyTest()
            isTestingApiKey = false
            notice = nil
            surfaceError = nil
        }
        .onDisappear {
            cancelMetadataAPIKeyTest()
        }
        .onChange(of: omdbApiKey) { _, newValue in
            guard MetadataSettingsPolicy.shouldInvalidateSavedState(
                newValue: newValue,
                baseline: initialOMDbApiKey
            ) else { return }
            isSaved = false
            notice = nil
            surfaceError = nil
        }
        .onChange(of: omdbPlan) { _, newValue in
            guard MetadataSettingsPolicy.shouldInvalidateSavedState(
                newPlan: newValue,
                baseline: initialOMDbPlan
            ) else { return }
            isSaved = false
            notice = nil
            surfaceError = nil
        }
        .onChange(of: tmdbApiKey) { _, newValue in
            guard MetadataSettingsPolicy.shouldInvalidateSavedState(
                newValue: newValue,
                baseline: initialTMDbApiKey
            ) else { return }
            isSaved = false
            notice = nil
            surfaceError = nil
        }
        .onChange(of: tmdbPlan) { _, newValue in
            guard MetadataSettingsPolicy.shouldInvalidateSavedState(
                newPlan: newValue,
                baseline: initialTMDbPlan
            ) else { return }
            isSaved = false
            notice = nil
            surfaceError = nil
        }
    }

    private var metadataProviderPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            metadataProviderCard(
                title: "TMDB",
                description: "Movies and TV shows: Home rows, search, title pages, seasons and episodes, cast, services and calendars.",
                linkTitle: "Open TMDB API Settings",
                linkDestination: MetadataSettingsPolicy.tmdbAPIKeyURL,
                planTitle: "TMDB images",
                standardTitle: "Standard",
                paidTitle: "Expanded",
                selection: $tmdbPlan,
                selectedPlanTitle: tmdbPlan == .paid ? "Expanded" : "Standard",
                setupStatus: MetadataSettingsPolicy.providerSetupStatus(
                    currentKey: tmdbApiKey, baselineKey: initialTMDbApiKey,
                    hasUnsavedPlanChange: MetadataSettingsPolicy.hasUnsavedPlanChange(current: tmdbPlan, baseline: initialTMDbPlan)
                ),
                planDescription: MetadataSettingsPolicy.tmdbPlanDescription(for: tmdbPlan)
            ) {
                SecureField("TMDB API key or read token", text: $tmdbApiKey)
                    // A filled secure field has no name of its own: VoiceOver would read bullets only.
                    .accessibilityLabel("TMDB API key or read token")
                PasteFieldButton { tmdbApiKey = $0 }
            }

            metadataPanelDivider

            metadataProviderCard(
                title: "OMDb (optional)",
                description: "Adds IMDb, Rotten Tomatoes and Metacritic ratings, and works on its own by IMDb ID.",
                linkTitle: "Get OMDb API Key",
                linkDestination: MetadataSettingsPolicy.omdbAPIKeyURL,
                planTitle: "OMDb Plan",
                standardTitle: "Free",
                paidTitle: "Paid",
                selection: $omdbPlan,
                selectedPlanTitle: omdbPlan == .paid ? "Paid" : "Free",
                setupStatus: MetadataSettingsPolicy.providerSetupStatus(
                    currentKey: omdbApiKey, baselineKey: initialOMDbApiKey,
                    hasUnsavedPlanChange: MetadataSettingsPolicy.hasUnsavedPlanChange(current: omdbPlan, baseline: initialOMDbPlan)
                ),
                planDescription: MetadataSettingsPolicy.omdbPlanDescription(for: omdbPlan),
                isOptional: true
            ) {
                SecureField("OMDb API Key", text: $omdbApiKey)
                    // A filled secure field has no name of its own: VoiceOver would read bullets only.
                    .accessibilityLabel("OMDb API key")
                PasteFieldButton { omdbApiKey = $0 }
            }

            metadataPanelDivider

            Text(MetadataSettingsPolicy.providerPrecedenceMessage(for: metadataConfiguration))
                .font(.caption)
                .foregroundStyle(MetadataSettingsPolicy.supportingTextColor)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MetadataSettingsPolicy.providerCardHorizontalPadding)
                .padding(.vertical, 14)
        }
        .background {
            RoundedRectangle(cornerRadius: MetadataSettingsPolicy.formSurfaceCornerRadius, style: .continuous)
                .fill(MetadataSettingsPolicy.formRowBackground)
        }
        .overlay {
            RoundedRectangle(cornerRadius: MetadataSettingsPolicy.formSurfaceCornerRadius, style: .continuous)
                .strokeBorder(MetadataSettingsPolicy.formSurfaceStroke, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: MetadataSettingsPolicy.formSurfaceCornerRadius, style: .continuous))
    }

    private var metadataFooterPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    metadataFooterActions
                    Spacer(minLength: 12)
                    metadataFooterStatus
                }
                VStack(alignment: .leading, spacing: 12) {
                    metadataFooterActions
                    metadataFooterStatus
                }
            }

            if let notice {
                SettingsNoticeBanner(notice: notice)
            }

            if let surfaceError {
                SettingsErrorBanner(error: surfaceError)
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: MetadataSettingsPolicy.formFooterCornerRadius, style: .continuous)
                .fill(MetadataSettingsPolicy.formRowBackground)
        }
        .overlay {
            RoundedRectangle(cornerRadius: MetadataSettingsPolicy.formFooterCornerRadius, style: .continuous)
                .strokeBorder(MetadataSettingsPolicy.formSurfaceStroke, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: MetadataSettingsPolicy.formFooterCornerRadius, style: .continuous))
    }

    @ViewBuilder
    private var metadataFooterActions: some View {
        metadataFooterActionButton(
            title: "Save changes",
            systemImage: "tray.and.arrow.down",
            isEnabled: hasUnsavedChanges && !isLoading,
            tint: VPColor.info
        ) {
            Task { await saveMetadataConfiguration() }
        }

        metadataFooterActionButton(
            title: isTestingApiKey ? "Testing" : "Test API Key",
            systemImage: isTestingApiKey ? "hourglass" : "checkmark.shield",
            isEnabled: !isTestingApiKey && metadataConfiguration.hasAnyProvider,
            tint: VPColor.success
        ) {
            beginMetadataAPIKeyTest()
        }
    }

    private var metadataPanelDivider: some View {
        Rectangle()
            .fill(MetadataSettingsPolicy.formDividerFill)
            .frame(height: 0.8)
    }

    private var normalizedOMDbApiKey: String? {
        MetadataSettingsPolicy.normalizedAPIKey(omdbApiKey)
    }

    private var normalizedTMDbApiKey: String? {
        MetadataSettingsPolicy.normalizedAPIKey(tmdbApiKey)
    }

    private var metadataConfiguration: MetadataProviderConfiguration {
        MetadataProviderConfiguration(
            omdbApiKey: normalizedOMDbApiKey,
            tmdbApiKey: normalizedTMDbApiKey,
            omdbPlan: omdbPlan,
            tmdbPlan: tmdbPlan
        )
    }

    private func metadataProviderCard<Field: View>(
        title: String,
        description: String,
        linkTitle: String,
        linkDestination: URL,
        planTitle: String,
        standardTitle: String,
        paidTitle: String,
        selection: Binding<MetadataProviderPlan>,
        selectedPlanTitle: String,
        setupStatus: MetadataSettingsPolicy.ProviderSetupStatus,
        planDescription: String,
        isOptional: Bool = false,
        @ViewBuilder field: () -> Field
    ) -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let fieldLayout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return VStack(alignment: .leading, spacing: MetadataSettingsPolicy.providerCardContentSpacing) {
            fieldLayout {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: stacked ? nil : 64, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)

                HStack(spacing: 8) {
                    field()
                }
                .padding(.leading, 12)
                .frame(minHeight: MetadataSettingsPolicy.apiKeyFieldMinHeight)
                .background {
                    RoundedRectangle(
                        cornerRadius: MetadataSettingsPolicy.apiKeyFieldCornerRadius,
                        style: .continuous
                    )
                    .fill(MetadataSettingsPolicy.apiKeyFieldFill)
                }
                .overlay {
                    RoundedRectangle(
                        cornerRadius: MetadataSettingsPolicy.apiKeyFieldCornerRadius,
                        style: .continuous
                    )
                    .strokeBorder(MetadataSettingsPolicy.apiKeyFieldStroke, lineWidth: 0.8)
                }
            }

            Text(description)
                .font(.footnote)
                .foregroundStyle(MetadataSettingsPolicy.supportingTextColor)
                .fixedSize(horizontal: false, vertical: true)

            metadataPlanSelector(
                title: planTitle,
                standardTitle: standardTitle,
                paidTitle: paidTitle,
                selection: selection
            )
            .frame(maxWidth: 520, alignment: .leading)

            metadataProviderLink(title: linkTitle, destination: linkDestination)
                .frame(maxWidth: .infinity, alignment: .leading)

            metadataPlanStateRow(
                title: planTitle,
                selectedTitle: selectedPlanTitle,
                status: setupStatus,
                isOptional: isOptional
            )

            Text(planDescription)
                .font(.footnote)
                .foregroundStyle(MetadataSettingsPolicy.supportingTextColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, MetadataSettingsPolicy.providerCardVerticalPadding)
        .padding(.horizontal, MetadataSettingsPolicy.providerCardHorizontalPadding)
        .accessibilityElement(children: .contain)
    }

    private func metadataPlanStateRow(
        title: String,
        selectedTitle: String,
        status: MetadataSettingsPolicy.ProviderSetupStatus,
        isOptional: Bool
    ) -> some View {
        let text: String
        let icon: String
        let tint: Color
        switch status {
        case .needsKey:
            text = MetadataSettingsPolicy.missingKeyStatus(isOptional: isOptional)
            icon = "key"
            tint = VPColor.textSecondary
        case .unsaved:
            text = "Unsaved changes"
            icon = "circle.dashed"
            tint = VPColor.warning
        case .saved:
            text = "\(title): \(selectedTitle), saved"
            icon = "checkmark.circle"
            tint = VPColor.success
        }
        return Label(text, systemImage: icon)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func metadataPlanSelector(
        title: String,
        standardTitle: String,
        paidTitle: String,
        selection: Binding<MetadataProviderPlan>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))

            HStack(spacing: 8) {
                metadataPlanOption(title: standardTitle, plan: .free, selection: selection)
                metadataPlanOption(title: paidTitle, plan: .paid, selection: selection)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func metadataProviderLink(title: String, destination: URL) -> some View {
        Link(destination: destination) {
            Label(title, systemImage: "arrow.up.right.square")
                .font(.footnote.weight(.medium))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .foregroundStyle(VPColor.info)
    }

    private func metadataPlanOption(
        title: String,
        plan: MetadataProviderPlan,
        selection: Binding<MetadataProviderPlan>
    ) -> some View {
        let isSelected = selection.wrappedValue == plan
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selection.wrappedValue = plan
            }
        } label: {
            Text(title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
                .frame(maxWidth: .infinity)
                .frame(minHeight: MetadataSettingsPolicy.planOptionMinHeight)
                .background {
                    // The plum selection, not a blue fill (journey J48).
                    if isSelected { VPNavSelectionBackground(isSelected: true, shape: VPPillShape()) }
                    else { VPPillShape().fill(MetadataSettingsPolicy.unselectedPlanFill) }
                }
                .overlay {
                    VPPillShape()
                        .strokeBorder(
                            isSelected ? MetadataSettingsPolicy.selectedPlanStroke : MetadataSettingsPolicy.unselectedPlanStroke,
                            lineWidth: isSelected ? 1.2 : 0.8
                        )
                }
                .shadow(color: isSelected ? MetadataSettingsPolicy.selectedPlanShadow : .clear, radius: 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) plan")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func metadataFooterActionButton(
        title: String,
        systemImage: String,
        isEnabled: Bool,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard isEnabled else { return }
            action()
        } label: {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(isEnabled ? .white : .white.opacity(0.62))
                .padding(.horizontal, 10)
                .frame(minWidth: MetadataSettingsPolicy.footerActionMinWidth)
                .frame(minHeight: MetadataSettingsPolicy.footerActionMinHeight)
                .background {
                    RoundedRectangle(cornerRadius: MetadataSettingsPolicy.footerActionCornerRadius, style: .continuous)
                        .fill(isEnabled ? tint.opacity(0.24) : Color.white.opacity(0.08))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: MetadataSettingsPolicy.footerActionCornerRadius, style: .continuous)
                        .strokeBorder(isEnabled ? tint.opacity(0.82) : Color.white.opacity(0.18), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityValue(isEnabled ? "Available" : "Unavailable")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    @ViewBuilder
    private var metadataFooterStatus: some View {
        if isSaved {
            metadataStatusChip(title: "Saved", systemImage: "checkmark.circle.fill", tint: VPColor.success)
        } else if hasUnsavedChanges {
            metadataStatusChip(title: "Unsaved", systemImage: "circle.dashed", tint: VPColor.warning)
        } else {
            metadataStatusChip(title: metadataConfiguration.isConfigured ? "Ready" : "Not configured", systemImage: "info.circle.fill", tint: VPColor.info)
        }
    }

    private func metadataStatusChip(title: String, systemImage: String, tint: Color) -> some View {
        Label(title, systemImage: systemImage)
            .font(.footnote.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                VPPillShape()
                    .fill(tint.opacity(0.14))
            }
            .overlay {
                VPPillShape()
                    .strokeBorder(tint.opacity(0.42), lineWidth: 0.8)
            }
            .frame(minWidth: 112, alignment: .leading)
    }

    private var hasUnsavedChanges: Bool {
        MetadataSettingsPolicy.hasUnsavedConfigurationChange(
            currentOMDb: omdbApiKey,
            baselineOMDb: initialOMDbApiKey,
            currentOMDbPlan: omdbPlan,
            baselineOMDbPlan: initialOMDbPlan,
            currentTMDb: tmdbApiKey,
            baselineTMDb: initialTMDbApiKey,
            currentTMDbPlan: tmdbPlan,
            baselineTMDbPlan: initialTMDbPlan
        )
    }

    private func saveMetadataConfiguration() async {
        let settingsManager = appState.settingsManager
        do {
            let configuration = metadataConfiguration
            // An empty field clears its key, and a plan is set, only where the page knew what was saved or the viewer changed it.
            let values: [(key: String, value: String?, isChanged: Bool)] = [
                (SettingsKeys.omdbApiKey, configuration.omdbApiKey, configuration.omdbApiKey != nil),
                (SettingsKeys.tmdbApiKey, configuration.tmdbApiKey, configuration.tmdbApiKey != nil),
                (SettingsKeys.omdbProviderPlan, configuration.omdbPlan.rawValue, configuration.omdbPlan != initialOMDbPlan),
                (SettingsKeys.tmdbProviderPlan, configuration.tmdbPlan.rawValue, configuration.tmdbPlan != initialTMDbPlan)
            ]
            for (key, value, isChanged) in values where isChanged || !unread.contains(key) {
                try await settingsManager.setString(key: key, value: value)
                unread.remove(key)
            }
            initialOMDbApiKey = configuration.omdbApiKey ?? ""
            initialTMDbApiKey = configuration.tmdbApiKey ?? ""
            initialOMDbPlan = configuration.omdbPlan
            initialTMDbPlan = configuration.tmdbPlan
            omdbApiKey = configuration.omdbApiKey ?? ""
            tmdbApiKey = configuration.tmdbApiKey ?? ""
            omdbPlan = configuration.omdbPlan
            tmdbPlan = configuration.tmdbPlan
            isSaved = configuration.isConfigured
            surfaceError = nil
            notice = MetadataSettingsPolicy.saveNotice(for: configuration)
            NotificationCenter.default.post(name: .metadataApiKeyDidChange, object: nil)
        } catch {
            isSaved = false
            notice = nil
            surfaceError = AppError(error)
        }
    }

    @MainActor
    private func beginMetadataAPIKeyTest() {
        guard !appState.isResettingAllData else { return }
        apiKeyTestTask?.cancel()
        apiKeyTestTask = Task { @MainActor in
            await testMetadataAPIKeys()
        }
    }

    @MainActor
    private func cancelMetadataAPIKeyTest() {
        apiKeyTestTask?.cancel()
        apiKeyTestTask = nil
        // The cancelled task's early-return paths never reach the flag reset;
        // clear it here so a retained settings view can't wedge in "Testing"
        // with the button permanently disabled.
        isTestingApiKey = false
    }

    @MainActor
    private func testMetadataAPIKeys() async {
        let configuration = metadataConfiguration
        guard configuration.hasAnyProvider else {
            notice = MetadataSettingsPolicy.missingAPIKeyNotice
            surfaceError = nil
            apiKeyTestTask = nil
            return
        }

        isTestingApiKey = true
        guard let outcome = await MetadataCredentialValidationRunner.validate(
            configuration: configuration,
            shouldContinue: {
                !Task.isCancelled && !appState.isResettingAllData
            }
        ) else {
            return
        }
        guard !Task.isCancelled, !appState.isResettingAllData else { return }
        isTestingApiKey = false
        apiKeyTestTask = nil

        let validProviders = outcome.validProviders
        let failedProviders = outcome.failedProviders

        if failedProviders.isEmpty {
            notice = .success(MetadataSettingsPolicy.validationSuccessMessage(providerNames: validProviders))
            surfaceError = nil
        } else if !MetadataSettingsPolicy.shouldSurfaceBlockingValidationError(
            validProviderCount: validProviders.count,
            failedProviderCount: failedProviders.count
        ),
            let firstFailure = failedProviders.first {
            notice = .warning(
                MetadataSettingsPolicy.partialValidationWarningMessage(
                    validProviderNames: validProviders,
                    failedProviderNames: failedProviders.map(\.name),
                    failureDescription: MetadataSettingsPolicy.validationFailureDescription(for: firstFailure.error)
                )
            )
            surfaceError = nil
        } else if let firstFailure = failedProviders.first {
            notice = nil
            surfaceError = AppError(firstFailure.error, fallback: .unknown(MetadataSettingsPolicy.validationFailureFallbackMessage))
        }
    }

    private func loadMetadataConfiguration() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let configuration = try await appState.settingsManager.getMetadataProviderConfiguration()
            initialOMDbApiKey = configuration.omdbApiKey ?? ""
            initialTMDbApiKey = configuration.tmdbApiKey ?? ""
            initialOMDbPlan = configuration.omdbPlan
            initialTMDbPlan = configuration.tmdbPlan
            omdbApiKey = configuration.omdbApiKey ?? ""
            tmdbApiKey = configuration.tmdbApiKey ?? ""
            omdbPlan = configuration.omdbPlan
            tmdbPlan = configuration.tmdbPlan
            unread = []
            isSaved = configuration.isConfigured
            surfaceError = nil
        } catch {
            // What is shown stays.
            isSaved = false
            surfaceError = AppError(error)
        }
    }
}
