import Observation
import SwiftUI

@Observable
@MainActor
final class PlayerSubtitleTranslationModel {
    enum Phase: Equatable {
        case idle, translating(completed: Int, total: Int), finished, readyToUse, cancelled, failed(String)
    }
    private struct Delivery {
        let index: Int
        let identity: UUID
        let language: SubtitleTranslationLanguage
    }

    private(set) var phase: Phase = .idle
    private(set) var destinations: [SubtitleTranslationDestination] = []
    private(set) var configurationMessage: String?
    private(set) var isLoadingDestinations = false
    private(set) var destinationNeedsRefresh = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var destinationGeneration = UUID()
    private var delivery: Delivery?
    var isTranslating: Bool { if case .translating = phase { true } else { false } }
    var deliveredLanguage: SubtitleTranslationLanguage? { delivery?.language }

    func presentationPhase(for engine: VPPlayerEngine) -> Phase {
        guard phase == .finished || phase == .readyToUse else { return phase }
        guard let delivery, engine.subtitleTranslationIdentity(for: delivery.index) == delivery.identity else { return .idle }
        return engine.subtitlesEnabled && engine.selectedSubtitleTrack == delivery.index ? .finished : .readyToUse
    }

    func deliveredTrack(for engine: VPPlayerEngine) -> VPPlayerEngine.InstalledSubtitleTranslation? {
        guard let delivery else { return nil }
        return engine.installedSubtitleTranslations.first { $0.id == delivery.identity && $0.trackID == delivery.index }
    }

    func loadDestinations(ai: AIAssistantManager, server: YAWFStreamClient,
                          canPublish: @MainActor () -> Bool = { true }) async {
        guard canPublish() else { return }
        let token = UUID()
        destinationGeneration = token
        isLoadingDestinations = true
        defer { if destinationGeneration == token { isLoadingDestinations = false } }
        var choices: [SubtitleTranslationDestination] = []
        var message: String?
        do { choices = try await ai.subtitleTranslationChoices().map { .ai($0) } }
        catch is CancellationError { return }
        catch { message = "AI configuration could not be read. Refresh to try again." }
        guard !Task.isCancelled, destinationGeneration == token, canPublish() else { return }
        do {
            if let choice = try await server.subtitleTranslationDestination() { choices.append(.server(choice)) }
        } catch is CancellationError { return }
        catch { message = "YAWF Stream configuration could not be read. Check its URL and connection settings." }
        guard !Task.isCancelled, destinationGeneration == token, canPublish() else { return }
        destinations = choices
        configurationMessage = message
        destinationNeedsRefresh = false
    }

    func start(source: SubtitleTranslationSource, language: SubtitleTranslationLanguage,
               destination: SubtitleTranslationDestination, engine: VPPlayerEngine,
               ai: AIAssistantManager, server: YAWFStreamClient,
               canPublish: @escaping @MainActor @Sendable () -> Bool = { true },
               select: @escaping @MainActor @Sendable (Int) -> Void) {
        guard canPublish() else { return }
        cancel()
        delivery = nil
        if let cached = engine.existingSubtitleTranslation(from: source, language: language) {
            selectInstalled(cached, language: language, engine: engine, select: select)
            return
        }
        guard !destinationNeedsRefresh else { phase = .failed(SubtitleTranslationError.destinationChanged.localizedDescription); return }
        let token = UUID()
        generation = token
        do { try engine.validateTranslationSource(source) }
        catch { phase = .failed(error.localizedDescription); return }
        phase = .translating(completed: 0, total: 0)
        job = Task { [weak self] in
            defer {
                if let self, self.generation == token { self.job = nil }
            }
            do {
                try Task.checkCancellation()
                guard canPublish() else { return }
                let translated: [SubtitleParser.SubtitleCue]
                switch destination {
                case .ai(let choice):
                    translated = try await SubtitleTranslationService.translate(source.cues, language: language, request: { batch, language in
                        guard await canPublish() else { throw CancellationError() }
                        try await engine.validateTranslationSource(source)
                        return try await ai.translateSubtitleBatch(batch, language: language, using: choice)
                    }, progress: { [weak self] completed, total in
                        guard await canPublish() else { return }
                        await self?.reportProgress(completed, total: total, token: token)
                    })
                case .server(let choice):
                    self?.reportProgress(0, total: 1, token: token)
                    translated = try await server.translateSubtitleCues(source.cues, language: language, using: choice)
                }
                let timeline = try await SubtitleCueTimeline.prepare(translated)
                try Task.checkCancellation()
                guard let self, self.generation == token, canPublish() else { return }
                let index = try engine.installSubtitleTranslation(timeline, from: source, language: language)
                self.selectInstalled(index, language: language, engine: engine, select: select)
            } catch {
                guard let self, self.generation == token, canPublish() else { return }
                if error is CancellationError { self.phase = .cancelled }
                else if let translationError = error as? SubtitleTranslationError {
                    self.destinationNeedsRefresh = translationError == .destinationChanged
                    self.phase = .failed(translationError.localizedDescription)
                }
                else if let serverError = error as? YAWFStreamError {
                    // Never echo a remote response body: it may include submitted dialogue.
                    switch serverError {
                    case .credentialsRequired, .twoFactorCodeRequired, .signInRequired, .savedSessionUnreadable,
                         .insecureHTTPLocalOnly, .invalidTwoFactorCode, .setupRequired, .notEnabled:
                        self.phase = .failed(serverError.localizedDescription)
                    default:
                        self.phase = .failed("YAWF Stream could not finish this translation. Check its connection, AI configuration and usage limits. The original track is unchanged.")
                    }
                } else {
                    self.phase = .failed("The selected AI provider could not finish this translation. Check its connection, model and usage limits. The original track is unchanged.")
                }
            }
        }
    }

    private func reportProgress(_ completed: Int, total: Int, token: UUID) {
        guard generation == token, isTranslating else { return }
        phase = .translating(completed: completed, total: total)
    }

    func cancel() {
        generation = UUID()
        job?.cancel()
        job = nil
        if isTranslating { phase = .cancelled }
    }

    func useExisting(from source: SubtitleTranslationSource, language: SubtitleTranslationLanguage,
                     engine: VPPlayerEngine, select: @MainActor @Sendable (Int) -> Void) {
        cancel()
        delivery = nil
        guard let index = engine.existingSubtitleTranslation(from: source, language: language) else {
            phase = .failed(SubtitleTranslationError.sourceChanged.localizedDescription)
            return
        }
        selectInstalled(index, language: language, engine: engine, select: select)
    }

    /// A completed track can be selected with captions off or another track
    /// active. This path has no destination, consent, or network request.
    @discardableResult
    func useInstalled(_ choice: VPPlayerEngine.InstalledSubtitleTranslation, engine: VPPlayerEngine,
                      canPublish: @MainActor () -> Bool = { true },
                      select: @MainActor @Sendable (Int) -> Void) -> Bool {
        guard canPublish(), !isTranslating, engine.subtitleTranslationIdentity(for: choice.trackID) == choice.id else { return false }
        selectInstalled(choice.trackID, language: choice.language, engine: engine, select: select)
        return presentationPhase(for: engine) == .finished
    }

    private func selectInstalled(_ index: Int, language: SubtitleTranslationLanguage,
                                 engine: VPPlayerEngine, select: @MainActor @Sendable (Int) -> Void) {
        guard let identity = engine.subtitleTranslationIdentity(for: index) else {
            phase = .failed(SubtitleTranslationError.sourceChanged.localizedDescription)
            return
        }
        let requestedGeneration = generation
        select(index)
        guard generation == requestedGeneration else { return }
        guard engine.subtitleTranslationIdentity(for: index) == identity else {
            phase = .failed(SubtitleTranslationError.sourceChanged.localizedDescription)
            return
        }
        delivery = Delivery(index: index, identity: identity, language: language)
        // Installing the cues doesn't guarantee the current playback owner
        // accepted selection. Keep the work available without claiming it is on.
        phase = engine.subtitlesEnabled && engine.selectedSubtitleTrack == index ? .finished : .readyToUse
    }
}

struct PlayerSubtitleTranslationView: View {
    let engine: VPPlayerEngine
    let ai: AIAssistantManager
    let server: YAWFStreamClient
    let select: @MainActor @Sendable (Int) -> Void
    var isImmersive = false
    var canPublish: @MainActor @Sendable () -> Bool = { true }
    /// Where the translation stands, for an owner that must not close the page over a running one.
    var onPhase: @MainActor (PlayerSubtitleTranslationModel.Phase) -> Void = { _ in }
    @State var model = PlayerSubtitleTranslationModel()
    @State private var language = SubtitleTranslationLanguage(rawValue: Locale.current.language.languageCode?.identifier ?? "en") ?? .english
    @State private var destinationID: String?
    @State private var review: Review?

    private struct Review: Equatable {
        let trackID: Int
        let revision: UInt64
        let language: SubtitleTranslationLanguage
        let destination: SubtitleTranslationDestination
    }

    private var destination: SubtitleTranslationDestination? { model.destinations.first { $0.id == destinationID } }
    private var visiblePhase: PlayerSubtitleTranslationModel.Phase { model.presentationPhase(for: engine) }
    private var showsNewTranslationChoices: Bool {
        let phase = visiblePhase
        return engine.subtitleTranslationSource != nil && phase != .finished && phase != .readyToUse
    }
    private var readyTrack: VPPlayerEngine.InstalledSubtitleTranslation? {
        visiblePhase == .readyToUse ? model.deliveredTrack(for: engine) : nil
    }
    private var libraryTracks: [VPPlayerEngine.InstalledSubtitleTranslation] {
        let deliveredID = model.deliveredTrack(for: engine)?.id
        return engine.installedSubtitleTranslations.filter { $0.id != deliveredID }
    }
    private var cachedTranslation: Int? {
        guard let source = engine.subtitleTranslationSource else { return nil }
        return engine.existingSubtitleTranslation(from: source, language: language)
    }

    private var proposedReview: Review? {
        guard let source = engine.subtitleTranslationSource, let destination else { return nil }
        return .init(trackID: source.trackID, revision: source.revision, language: language, destination: destination)
    }

    var body: some View {
        Group {
            if isImmersive { compactSurface } else { windowSurface }
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if !isImmersive, let mode = SubtitleTranslationSimulatorQA.mode, mode != "server", mode != "unconfigured" {
                _ = await ai.registerProvider(kind: .openAI, provider: SubtitleTranslationSimulatorQA.Provider(mode: mode))
            }
            #endif
            await model.loadDestinations(ai: ai, server: server, canPublish: canPublish)
            #if DEBUG && targetEnvironment(simulator)
            if !isImmersive, SubtitleTranslationSimulatorQA.mode != "unconfigured" { await runTranslationQAIfRequested() }
            #endif
        }
        .onChange(of: engine.subtitleTranslationRevision) { _, _ in
            review = nil
            if model.isTranslating { model.cancel() }
        }
        .onChange(of: engine.subtitlesEnabled) { _, enabled in if !enabled { review = nil; model.cancel() } }
        // A cancelled job is nothing running, whichever of these two speaks last when the page is left.
        .onChange(of: model.phase, initial: true) { _, phase in onPhase(phase == .cancelled ? .idle : phase) }
        .onDisappear {
            model.cancel()
            // Nothing runs any more, and a failure was read on this page: it is not told again later.
            onPhase(.idle)
        }
    }

    private var windowSurface: some View {
        List {
            #if DEBUG && targetEnvironment(simulator)
            if SubtitleTranslationSimulatorQA.mode != nil {
                Section { Text("Simulator fixture. No external AI requests are sent.").font(.callout).foregroundStyle(.secondary) }
            }
            #endif
            Section {
                switch visiblePhase {
                case .idle:
                    if engine.subtitleTranslationSource != nil {
                        Text(cachedTranslation == nil ? "Provider charges may apply. Choose a destination and review what is sent before translating." : "This translation is already available. Reusing it sends no request.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if !libraryTracks.isEmpty {
                        Text("Choose a translation already loaded for this video. No text is sent.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                case .translating(let completed, let total):
                    if total > 1 {
                        ProgressView("Translating batch \(min(completed + 1, total)) of \(total)…", value: Double(completed), total: Double(total))
                    } else { ProgressView("Translating…") }
                case .finished, .readyToUse:
                    completionStatus
                    if let readyTrack { useTranslationButton(readyTrack) }
                case .cancelled:
                    Text("Translation cancelled. Your original track is unchanged.")
                case .failed(let message):
                    Text(message).foregroundStyle(.secondary)
                }
            }
            if !libraryTracks.isEmpty, !model.isTranslating {
                Section("Session Translations") { translationLibrary }
            }
            if visiblePhase != .readyToUse, visiblePhase != .finished,
               engine.subtitleTranslationSource != nil || libraryTracks.isEmpty {
                Section("Original Track") {
                    if let source = engine.subtitleTranslationSource {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.name)
                            Text("\(source.cues.count) timed cues. Original kept unchanged. The translation is plain text: styling and positions aren’t kept.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(SubtitleTranslationError.noText.localizedDescription)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if showsNewTranslationChoices {
                Section("Translation") {
                    Picker("Translate into", selection: $language) {
                        ForEach(SubtitleTranslationLanguage.allCases) { Text($0.name).tag($0) }
                    }
                    if cachedTranslation == nil {
                        Picker("Send text to", selection: $destinationID) {
                            Text("Choose a destination").tag(String?.none)
                            ForEach(model.destinations) { Text($0.name).tag(Optional($0.id)) }
                        }
                        if model.isLoadingDestinations { ProgressView("Reading configuration…") }
                        else if model.destinations.isEmpty {
                            Text("Configure an AI provider or enable YAWF Stream in Settings, then refresh. No provider is selected automatically.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if let message = model.configurationMessage { Text(message).font(.callout).foregroundStyle(.secondary) }
                        if let destination {
                            SubtitleTranslationDisclosure(destination: destination)
                        }
                    }
                }
                .disabled(model.isTranslating)
            }
            Section {
                Text("Translations stay in this playback session. Apple Theater offers them as subtitle choices when the source supports it. Otherwise VPStudio displays the selected translation over the video.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(.black.opacity(0.88))
        .navigationTitle("Translate")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if model.isTranslating { Button("Cancel Translation", role: .cancel) { model.cancel() }.buttonStyle(VPBarButtonStyle(isText: true)) }
                else if showsNewTranslationChoices { startButton(cachedTranslation == nil ? "Translate and Use" : "Use Translation").buttonStyle(VPBarButtonStyle(isText: true)) }
            }
            ToolbarItem(placement: .primaryAction) {
                if showsNewTranslationChoices && cachedTranslation == nil {
                    Button("Refresh", systemImage: "arrow.clockwise", action: refresh).buttonStyle(VPBarButtonStyle())
                        .disabled(model.isTranslating || model.isLoadingDestinations)
                }
            }
        }
    }

    private var compactSurface: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    compactStatus
                    if !libraryTracks.isEmpty, review == nil, !model.isTranslating {
                        Text("Session Translations").font(.headline).accessibilityAddTraits(.isHeader)
                        translationLibrary
                    }
                    if let source = engine.subtitleTranslationSource, showsNewTranslationChoices {
                        Text(source.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Text("\(source.cues.count) timed cues · Original kept").font(.callout).foregroundStyle(.secondary)
                    } else if libraryTracks.isEmpty, visiblePhase != .finished, visiblePhase != .readyToUse {
                        Text(SubtitleTranslationError.noText.localizedDescription)
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let review {
                        Text("\(review.language.name) · \(review.destination.name)")
                            .font(.headline).fixedSize(horizontal: false, vertical: true)
                        SubtitleTranslationDisclosure(destination: review.destination)
                    } else if !model.isTranslating && showsNewTranslationChoices {
                        Picker("Translate into", selection: $language) {
                            ForEach(SubtitleTranslationLanguage.allCases) { Text($0.name).tag($0) }
                        }
                        if cachedTranslation != nil {
                            Text("Reuse the translation without sending another request.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Picker("Send text to", selection: $destinationID) {
                                Text("Choose a destination").tag(String?.none)
                                ForEach(model.destinations) { Text($0.name).tag(Optional($0.id)) }
                            }
                            if model.isLoadingDestinations { ProgressView("Reading configuration…") }
                            else if model.destinations.isEmpty {
                                Text("Configure an AI provider or YAWF Stream in Settings, then refresh.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            if let message = model.configurationMessage { Text(message).font(.callout).foregroundStyle(.secondary) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
            .id(review != nil)
            .frame(minHeight: 120, idealHeight: 238, maxHeight: 238)
            FlowLayout(spacing: 10) {
                if model.isTranslating {
                    Button("Cancel Translation", role: .cancel) { model.cancel() }
                } else if let readyTrack {
                    useTranslationButton(readyTrack)
                } else if showsNewTranslationChoices {
                    if let review {
                        Button("Change Choices") { self.review = nil }
                        Button("Translate and Use") {
                            guard proposedReview == review, !model.destinationNeedsRefresh else { return }
                            self.review = nil
                            translateOrUse()
                        }
                        .disabled(proposedReview != review || model.destinationNeedsRefresh)
                        .accessibilityIdentifier("player.immersive.translate.confirm")
                    } else if cachedTranslation != nil {
                        startButton("Use Translation")
                    } else {
                        Button("Refresh Providers", systemImage: "arrow.clockwise", action: refresh)
                            .disabled(model.isLoadingDestinations)
                        Button("Review Translation") { review = proposedReview }
                            .disabled(proposedReview == nil || model.destinationNeedsRefresh || model.isLoadingDestinations)
                            .accessibilityIdentifier("player.immersive.translate.review")
                    }
                }
            }
        }
    }

    @ViewBuilder private var compactStatus: some View {
        switch visiblePhase {
        case .idle: EmptyView()
        case .translating(let completed, let total):
            if total > 1 { ProgressView("Translating…", value: Double(completed), total: Double(total)) }
            else { ProgressView("Translating…") }
        case .finished, .readyToUse:
            completionStatus
        case .cancelled: Text("Translation cancelled. Your original track is unchanged.")
        case .failed(let message): Text(message).foregroundStyle(.secondary)
        }
    }

    private var completionStatus: some View {
        SubtitleTranslationUseStatus(languageName: (model.deliveredLanguage ?? language).name,
                                     isSelected: visiblePhase == .finished, hasUseAction: readyTrack != nil)
    }

    private var translationLibrary: some View {
        SubtitleTranslationLibraryRows(choices: libraryTracks,
            selectedTrackID: engine.subtitlesEnabled ? engine.selectedSubtitleTrack : nil,
            pick: useInstalled)
    }

    private func useTranslationButton(_ track: VPPlayerEngine.InstalledSubtitleTranslation) -> some View {
        SubtitleTranslationUseButton { useInstalled(track) }
    }

    private func useInstalled(_ track: VPPlayerEngine.InstalledSubtitleTranslation) {
        model.useInstalled(track, engine: engine, canPublish: canPublish, select: select)
    }

    private func refresh() {
        destinationID = nil
        review = nil
        Task { await model.loadDestinations(ai: ai, server: server, canPublish: canPublish) }
    }

    private func startButton(_ title: String) -> some View {
        Button(title, action: translateOrUse)
        .disabled(engine.subtitleTranslationSource == nil
            || (cachedTranslation == nil && (destination == nil || model.destinationNeedsRefresh || model.isLoadingDestinations)))
        .accessibilityIdentifier("player.subtitles.translate.confirm")
    }

    private func translateOrUse() {
        guard canPublish(), let source = engine.subtitleTranslationSource else { return }
        if engine.existingSubtitleTranslation(from: source, language: language) != nil {
            model.useExisting(from: source, language: language, engine: engine, select: select)
            return
        }
        guard let destination else { return }
        model.start(source: source, language: language, destination: destination,
            engine: engine, ai: ai, server: server, canPublish: canPublish, select: select)
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runTranslationQAIfRequested() async {
        guard let mode = SubtitleTranslationSimulatorQA.mode,
              let source = engine.subtitleTranslationSource, source.name == "subtitle-translation.srt",
              let choice = model.destinations.first(where: {
                  if mode == "server", case .server(let server) = $0 { return server.serverName == "127.0.0.1" }
                  if mode != "server", case .ai(let ai) = $0 { return ai.kind == .openAI }
                  return false
              }) else { return }
        language = .french
        destinationID = choice.id
        guard await SubtitleTranslationSimulatorQA.hold("consent", engine: engine) else { return }
        guard !Task.isCancelled else { return }
        model.start(source: source, language: language, destination: choice, engine: engine, ai: ai, server: server, select: select)
        guard await SubtitleTranslationSimulatorQA.hold("translating", engine: engine) else { model.cancel(); return }
        if mode == "cancel" { model.cancel() }
        for _ in 0..<1_200 {
            guard !Task.isCancelled else { return }
            if !model.isTranslating { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if mode == "retry", case .failed = model.phase {
            guard await SubtitleTranslationSimulatorQA.hold("failed", engine: engine) else { return }
            guard !Task.isCancelled else { return }
            model.start(source: source, language: language, destination: choice, engine: engine, ai: ai, server: server, select: select)
            guard await SubtitleTranslationSimulatorQA.hold("retrying", engine: engine) else { model.cancel(); return }
            for _ in 0..<1_200 {
                guard !Task.isCancelled else { return }
                if !model.isTranslating { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        let state = model.phase == .finished ? "finished" : model.phase == .cancelled ? "cancelled" : "rejected"
        guard await SubtitleTranslationSimulatorQA.hold(state, engine: engine) else { return }
        guard !Task.isCancelled else { return }
        SubtitleTranslationSimulatorQA.record("menuObserved", engine: engine)
    }
    #endif
}

struct SubtitleTranslationUseStatus: View {
    let languageName: String
    let isSelected: Bool
    var hasUseAction = false

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label(isSelected ? "\(languageName) translation is selected" : "\(languageName) translation is ready",
                  systemImage: isSelected ? "checkmark.circle" : "captions.bubble")
                .font(.headline)
            Text(isSelected
                 ? "Return to Subtitles to switch between the translation, the original and Off."
                 : hasUseAction ? "Choose Use Translation to turn it on. No text is sent."
                 : "It isn’t selected yet. Find it in Subtitles.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct SubtitleTranslationUseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Use Translation", systemImage: "captions.bubble")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .accessibilityHint("Selects the loaded translation without sending any text.")
        .accessibilityIdentifier("player.subtitles.translate.useReady")
    }
}

struct SubtitleTranslationLibraryRows: View {
    let choices: [VPPlayerEngine.InstalledSubtitleTranslation]
    let selectedTrackID: Int?
    let pick: (VPPlayerEngine.InstalledSubtitleTranslation) -> Void

    var body: some View {
        ForEach(choices) { choice in
            let selected = choice.trackID == selectedTrackID
            Button { pick(choice) } label: {
                Label(choice.name, systemImage: selected ? "checkmark.circle.fill" : "captions.bubble")
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint("Selects this translation without sending any text.")
        }
    }
}

struct SubtitleTranslationDisclosure: View {
    let destination: SubtitleTranslationDestination

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(destination.disclosure)
            if case .ai(let choice) = destination { Text("Model: \(choice.model)") }
            Text("Only the selected caption text is submitted, not your watch history or assistant context. AI can mistranslate dialogue. Cancelling stops remaining work; requests already sent may still incur charges.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG && targetEnvironment(simulator)
enum SubtitleTranslationSimulatorQA {
    static var mode: String? {
        guard FunctionalSimulatorQA.isEnabled,
              let mode = ProcessInfo.processInfo.environment["VPSTUDIO_QA_SUBTITLE_TRANSLATION"],
              ["success", "cancel", "retry", "server", "unconfigured"].contains(mode) else { return nil }
        return mode
    }

    static var stateURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VPStudio/subtitle-translation-qa.json")
    }

    static var acknowledgementURL: URL { stateURL.deletingLastPathComponent().appendingPathComponent("subtitle-translation-qa-ack.json") }

    @discardableResult @MainActor static func record(_ state: String, engine: VPPlayerEngine) -> String {
        let stageID = UUID().uuidString
        let payload: [String: Any] = ["state": state, "stageID": stageID, "pid": ProcessInfo.processInfo.processIdentifier, "clock": engine.currentTime,
            "selected": engine.selectedSubtitleTrack, "tracks": engine.subtitleTracks.count,
            "translated": engine.isTranslatedSubtitleTrack(engine.selectedSubtitleTrack),
            "text": engine.currentSubtitleText ?? "", "playing": engine.isPlaying]
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: .sortedKeys) { try? data.write(to: stateURL, options: .atomic) }
        PlaybackTrace.emit("QA subtitle translation state=\(state)")
        return stageID
    }

    @MainActor static func hold(_ state: String, engine: VPPlayerEngine) async -> Bool {
        let stageID = record(state, engine: engine)
        for _ in 0..<1_400 {
            guard !Task.isCancelled else { return false }
            if acknowledged(stageID: stageID) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        record("captureTimedOut", engine: engine)
        return false
    }

    static func acknowledged(stageID: String) -> Bool {
        guard let data = try? Data(contentsOf: acknowledgementURL),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return value["stageID"] as? String == stageID && value["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier)
    }

    static func waitForProgressAcknowledgement(_ state: String) async throws {
        for _ in 0..<1_400 {
            try Task.checkCancellation()
            if let data = try? Data(contentsOf: stateURL),
               let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               value["state"] as? String == state,
               value["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier),
               let stage = value["stageID"] as? String, acknowledged(stageID: stage) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CancellationError()
    }

    actor Provider: AIProvider {
        nonisolated let providerKind = AIProviderKind.openAI
        let mode: String
        private var calls = 0
        init(mode: String) { self.mode = mode }
        func complete(system: String, userMessage: String) async throws -> AIProviderResponse {
            struct Input: Decodable { let lines: [SubtitleTranslationPolicy.Line] }
            struct Reply: Encodable { let lines: [SubtitleTranslationPolicy.Line] }
            let input = try JSONDecoder().decode(Input.self, from: Data(userMessage.utf8))
            guard system == SubtitleTranslationPolicy.systemPrompt,
                  input.lines.allSatisfy({ ["Hello there.", "Another speaker."].contains($0.text) }) else { throw AIError.invalidResponse }
            calls += 1
            try await SubtitleTranslationSimulatorQA.waitForProgressAcknowledgement(calls == 1 ? "translating" : "retrying")
            try await Task.sleep(for: .seconds(mode == "cancel" ? 20 : 1))
            let content: String
            if mode == "retry", calls == 1 { content = "incomplete fixture reply" }
            else {
                content = String(decoding: try JSONEncoder().encode(Reply(lines: input.lines.map {
                    .init(id: $0.id, text: $0.text == "Hello there." ? "Bonjour." : "Une autre personne.")
                })), as: UTF8.self)
            }
            return .init(provider: .openAI, content: content, model: "simulator-fixture-only", inputTokens: 0, outputTokens: 0)
        }
    }
}
#endif
