import Foundation
import Observation
import SwiftUI

struct SearchAssistantPick: Identifiable, Equatable, Sendable {
    let preview: MediaPreview
    let reason: String
    var id: String { preview.id }
}

struct SearchAssistantSuggestion: Decodable, Sendable {
    let title: String
    let year: Int?
    let type: MediaType?
    let reason: String

    init(_ local: AIMovieRecommendation) {
        title = local.title
        year = local.year
        type = local.type
        reason = local.reason
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let title = try fields.decode(String.self, forKey: .title).trimmingCharacters(in: .whitespacesAndNewlines)
        let year = try fields.decodeIfPresent(Int.self, forKey: .year)
        let reason = try fields.decode(String.self, forKey: .reason)
        guard !title.isEmpty, title.utf16.count <= 200, reason.utf8.count <= 2_400,
              year.map({ (1800...3000).contains($0) }) ?? true else { throw YAWFStreamError.invalidResponse }
        self.title = title
        self.year = year
        self.reason = reason
        type = try fields.decodeIfPresent(MediaType.self, forKey: .mediaType)
        // Ignore AI-supplied media IDs and artwork. The catalog supplies them.
    }

    private enum CodingKeys: String, CodingKey { case title, year, reason, mediaType }
}

enum SearchAssistantPromptPolicy {
    static func validPrompt(_ raw: String) -> String? {
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !prompt.isEmpty && !exceedsLimit(prompt) ? prompt : nil
    }

    static func exceedsLimit(_ raw: String) -> Bool {
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.count > 500 || prompt.utf8.count > 2_000
    }
}

enum SearchAssistantCatalog {
    static let maximumPicks = 8
    private static let batchSize = 4

    static func match(_ recommendation: AIMovieRecommendation, in items: [MediaPreview]) -> MediaPreview? {
        match(SearchAssistantSuggestion(recommendation), in: items)
    }

    static func match(_ recommendation: SearchAssistantSuggestion, in items: [MediaPreview]) -> MediaPreview? {
        let title = normalized(recommendation.title)
        guard !title.isEmpty else { return nil }
        var match: MediaPreview?
        for item in items where recommendation.type == nil || item.type == recommendation.type {
            guard normalized(item.title) == title || normalized(item.catalogOriginalTitle ?? "") == title else { continue }
            guard !item.id.isEmpty, recommendation.year == nil || recommendation.year == item.year else { continue }
            // Missing year and duplicate editions must not silently open a
            // remake, and a model-supplied ID cannot adjudicate a tie.
            if let match, match.id != item.id || match.type != item.type { return nil }
            if match == nil { match = item }
        }
        return match
    }

    static func resolve(_ suggestions: [AIMovieRecommendation], using provider: any MetadataProvider,
                        budget: Duration = .seconds(2)) async -> [SearchAssistantPick] {
        await resolve(suggestions.map(SearchAssistantSuggestion.init), using: provider, budget: budget)
    }

    static func resolve(_ suggestions: [SearchAssistantSuggestion], using provider: any MetadataProvider,
                        budget: Duration = .seconds(2)) async -> [SearchAssistantPick] {
        let candidates = Array(suggestions.prefix(maximumPicks))
        var picks: [SearchAssistantPick] = []
        var seen = Set<String>()
        for offset in stride(from: 0, to: candidates.count, by: batchSize) {
            guard !Task.isCancelled else { return [] }
            let indexed = await withTaskGroup(of: (Int, SearchAssistantPick?).self) { group in
                for index in offset..<min(offset + batchSize, candidates.count) {
                    let suggestion = candidates[index]
                    group.addTask {
                        let match = await optionalCatalogLookup(budget: budget) {
                            guard !Task.isCancelled, let page = try? await provider.search(query: suggestion.title,
                                type: suggestion.type, page: 1, year: suggestion.year, language: nil) else { return nil as MediaPreview? }
                            return Self.match(suggestion, in: page.items)
                        }
                        return (index, match.map { SearchAssistantPick(preview: $0, reason: suggestion.reason) })
                    }
                }
                var result: [(Int, SearchAssistantPick?)] = []
                for await entry in group { result.append(entry) }
                return result
            }
            for (_, pick) in indexed.sorted(by: { $0.0 < $1.0 }) {
                if let pick, seen.insert(pick.id).inserted { picks.append(pick) }
            }
        }
        return Task.isCancelled ? [] : picks
    }

    private static func normalized(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }
}

@MainActor @Observable
final class SearchAssistantWorkspace: Identifiable {
    let id = UUID()
    enum State: Equatable {
        case checkingProfile
        case profileUnavailable
        case ready
        case requesting
        case checkingCatalog
        case needsProvider
        case providerUnread
        case noSuggestions
        case failed
        case results([SearchAssistantPick])
    }

    private(set) var state: State = .ready
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var suggestions: [SearchAssistantSuggestion] = []
    @ObservationIgnored private var serverScope: YAWFServerAssistantScope?
    private let recommend: (@Sendable (String) async throws -> [SearchAssistantSuggestion])?
    private let catalog: any MetadataProvider
    let serverAccess: YAWFCatalogAccess?

    init(catalog: any MetadataProvider, recommend: @escaping @Sendable (String) async throws -> [AIMovieRecommendation]) {
        self.catalog = catalog
        self.recommend = { try await recommend($0).map(SearchAssistantSuggestion.init) }
        serverAccess = nil
    }

    init(server access: YAWFCatalogAccess) {
        catalog = YAWFCatalogProvider(access: access)
        recommend = nil
        serverAccess = access
        state = .checkingProfile
    }

    var isWorking: Bool { state == .requesting || state == .checkingCatalog }
    var canShowPrompt: Bool { state != .checkingProfile && state != .profileUnavailable }

    func prepare() async {
        guard let serverAccess, state == .checkingProfile else { return }
        let expected = generation
        do {
            let scope = try await serverAccess.client.serverAssistantScope(using: serverAccess)
            guard generation == expected, !Task.isCancelled else { return }
            serverScope = scope
            state = .ready
        } catch {
            guard generation == expected, !Task.isCancelled else { return }
            retireServerProfile()
        }
    }

    private func retireServerProfile() {
        serverScope = nil
        suggestions = []
        state = .profileUnavailable
    }

    func submit(_ raw: String) {
        guard let prompt = SearchAssistantPromptPolicy.validPrompt(raw), canShowPrompt, !isWorking else { return }
        generation += 1
        let expected = generation
        let recommend = recommend, serverAccess = serverAccess, serverScope = serverScope
        suggestions = []
        state = .requesting
        task = Task { [weak self] in
            do {
                let response: [SearchAssistantSuggestion]
                if let serverAccess, let serverScope {
                    response = try await serverAccess.client.serverAssistantRecommendations(prompt, scope: serverScope)
                } else if let recommend {
                    response = try await recommend(prompt)
                } else {
                    throw YAWFCatalogError.accessDenied
                }
                guard let self, !Task.isCancelled, self.generation == expected else { return }
                self.suggestions = Array(response.prefix(SearchAssistantCatalog.maximumPicks))
                if self.suggestions.isEmpty {
                    self.state = .noSuggestions
                } else {
                    await self.checkCatalog(generation: expected)
                }
            } catch {
                guard let self, !Task.isCancelled, self.generation == expected else { return }
                if serverAccess != nil, error is YAWFCatalogError { self.retireServerProfile() }
                else if case AIError.noProviderConfigured = error { self.state = .needsProvider }
                else if case AIError.providerChoiceUnreadable = error { self.state = .providerUnread }
                else { self.state = .failed }
            }
        }
    }

    func retryCatalog() {
        guard !isWorking, !suggestions.isEmpty else { return }
        generation += 1
        let expected = generation
        state = .checkingCatalog
        task = Task { [weak self] in await self?.checkCatalog(generation: expected) }
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        if isWorking { state = .ready }
    }

    func destination(for pick: SearchAssistantPick) -> MediaPreview? {
        guard case .results(let picks) = state, picks.contains(pick) else { return nil }
        return pick.preview
    }

    func confirmedDestination(for pick: SearchAssistantPick) async -> MediaPreview? {
        guard let preview = destination(for: pick) else { return nil }
        let expected = generation
        do { try await verifyServerProfile() }
        catch {
            if generation == expected && !Task.isCancelled { retireServerProfile() }
            return nil
        }
        guard generation == expected, !Task.isCancelled, destination(for: pick) == preview else { return nil }
        return preview
    }

    private func checkCatalog(generation expected: Int) async {
        guard generation == expected, !Task.isCancelled else { return }
        state = .checkingCatalog
        do {
            try await verifyServerProfile()
            guard generation == expected, !Task.isCancelled else { return }
            let picks = await SearchAssistantCatalog.resolve(suggestions, using: catalog)
            try await verifyServerProfile()
            guard generation == expected, !Task.isCancelled else { return }
            state = .results(picks)
        } catch {
            if generation == expected && !Task.isCancelled { retireServerProfile() }
        }
    }

    private func verifyServerProfile() async throws {
        guard let serverAccess else { return }
        guard let serverScope else { throw YAWFCatalogError.accessDenied }
        try await serverAccess.client.verifyServerAssistantScope(serverScope)
    }
}

struct SearchAssistantSheet: View {
    @State private var prompt = ""
    let workspace: SearchAssistantWorkspace
    let onClose: () -> Void
    let onDetails: (MediaPreview) -> Void

    private let examples = ["Cozy mysteries for a rainy night", "Mind-bending sci-fi from the 2010s", "Feel-good animated movies"]

    static let outcomeID = "search.assistant.outcome"

    var body: some View {
        ScrollViewReader { scroll in
            VPPageShell(title: "AI Assistant", subtitle: "Describe what you feel like watching.", suppressesBackgroundMaterial: true) {
                if workspace.canShowPrompt {
                    SearchAssistantPromptCard(prompt: $prompt, working: workspace.isWorking, examples: examples,
                        onRecommend: { workspace.submit(prompt) }, onCancel: workspace.cancel,
                        usesServer: workspace.serverAccess != nil, showsAction: false)
                }
                VStack(alignment: .leading, spacing: VPSpace.normal) { outcome }
                    .id(Self.outcomeID)
            }
            // Recommend stays in view in a bar fixed at the sheet's bottom (acceptance Turn AA,
            // as the metadata sheet's Save bar); the prompt and results scroll above it.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if workspace.canShowPrompt { actionBar }
            }
            // When an answer arrives, bring it into view: at the largest size it landed below
            // the fold with no visible change.
            .onChange(of: SearchAssistantOutcomeScroll.target(for: workspace.state)) { _, target in
                guard target else { return }
                withAnimation(.easeOut(duration: 0.25)) { scroll.scrollTo(Self.outcomeID, anchor: .top) }
            }
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done", action: onClose).buttonStyle(VPBarButtonStyle(isText: true)) } }
        .task { await workspace.prepare() }
        .onDisappear { workspace.cancel() }
    }

    private var actionBar: some View {
        HStack {
            if workspace.isWorking {
                Button("Cancel Request", action: workspace.cancel).buttonStyle(VPButtonStyle(kind: .secondary))
            } else {
                Button("Recommend", systemImage: "sparkles") { workspace.submit(prompt) }
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .disabled(SearchAssistantPromptPolicy.validPrompt(prompt) == nil)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, VPSpace.roomy)
        .padding(.vertical, VPSpace.snug)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }

    @ViewBuilder private var outcome: some View {
        switch workspace.state {
        case .checkingProfile:
            ProgressView("Checking your YAWF profile…")
        case .profileUnavailable:
            status("YAWF Assistant unavailable", "Open Assistant again on a signed-in, unrestricted YAWF profile.") { EmptyView() }
        case .ready:
            EmptyView()
        case .requesting:
            ProgressView("Finding suggestions…")
        case .checkingCatalog:
            ProgressView("Checking titles in your catalog…")
        case .needsProvider:
            status("Connect an AI provider", "Set the provider for VPStudio before requesting recommendations.") {
                NavigationLink("Open AI Settings") { AISettingsView() }.buttonStyle(VPButtonStyle(kind: .secondary))
            }
        case .providerUnread:
            status("Which AI provider?", AIError.providerChoiceUnreadable.errorDescription ?? "") {
                NavigationLink("Open AI Settings") { AISettingsView() }.buttonStyle(VPButtonStyle(kind: .secondary))
            }
        case .noSuggestions:
            status("No suggestions yet", "Try a different mood, genre or decade.") { EmptyView() }
        case .failed:
            status("Couldn’t get recommendations", workspace.serverAccess == nil
                ? "Check your AI provider or try the request again."
                : "Check whether your YAWF server has an AI provider configured, then try again.") { EmptyView() }
        case .results(let picks):
            if picks.isEmpty {
                status("No catalog matches", "None of the suggestions could be confirmed. Check the catalog again without sending another AI request.") {
                    Button("Check Catalog Again", action: workspace.retryCatalog).buttonStyle(VPButtonStyle(kind: .secondary))
                }
            } else {
                VPSectionHeader(title: "Verified titles", systemImage: "sparkles").accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: VPSpace.normal) {
                    ForEach(picks) { pick in
                        SearchAssistantResultCard(pick: pick) {
                            Task { if let preview = await workspace.confirmedDestination(for: pick) { onDetails(preview) } }
                        }
                    }
                }
            }
        }
    }

    private func status<Actions: View>(_ title: String, _ message: String, @ViewBuilder actions: () -> Actions) -> some View {
        let footer = actions()
        return VPCard {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text(title).font(.headline)
                Text(message).foregroundStyle(VPColor.textSecondary)
                footer
            }
        }
    }
}

/// Which states are an answer the viewer should be shown (scrolled to) when they arrive.
enum SearchAssistantOutcomeScroll {
    static func target(for state: SearchAssistantWorkspace.State) -> Bool {
        switch state {
        case .results, .noSuggestions, .failed, .needsProvider, .providerUnread, .profileUnavailable: true
        case .checkingProfile, .ready, .requesting, .checkingCatalog: false
        }
    }
}

struct SearchAssistantPromptCard: View {
    @Binding var prompt: String
    let working: Bool
    let examples: [String]
    let onRecommend: () -> Void
    let onCancel: () -> Void
    var usesServer = false
    /// False in the sheet, which keeps Recommend in its fixed bar.
    var showsAction = true

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                Text("What should I watch?").font(.headline).accessibilityAddTraits(.isHeader)
                TextField("Describe a mood or genre", text: $prompt, axis: .vertical)
                    .lineLimit(2...5).textFieldStyle(.roundedBorder).disabled(working)
                    .accessibilityIdentifier("search.assistant.prompt")
                Text(usesServer
                    ? "Your prompt goes to the AI provider set on your YAWF server. VPStudio does not send its local viewing history or preferences."
                    : "Sends this prompt and your recommendation context to your configured AI provider. Suggestions are checked against your catalog.")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                if SearchAssistantPromptPolicy.exceedsLimit(prompt) {
                    Text("This prompt is too long. Shorten it to continue.").font(VPFont.caption).foregroundStyle(VPColor.warning)
                }
                if showsAction {
                    if working {
                        Button("Cancel Request", action: onCancel).buttonStyle(VPButtonStyle(kind: .secondary))
                    } else {
                        Button("Recommend", systemImage: "sparkles", action: onRecommend)
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .disabled(SearchAssistantPromptPolicy.validPrompt(prompt) == nil)
                    }
                }
                if !working && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: VPSpace.tight) {
                        Text("Try a prompt").font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        ForEach(examples, id: \.self) { example in
                            Button { prompt = example } label: {
                                Text(example).fixedSize(horizontal: false, vertical: true)
                            }
                            .buttonStyle(VPButtonStyle(kind: .tertiary))
                            .accessibilityHint("Fills the prompt without sending it.")
                        }
                    }
                }
            }
        }
    }
}

struct SearchAssistantResultCard: View {
    let pick: SearchAssistantPick
    let onDetails: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VPCard {
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.normal))
                : AnyLayout(HStackLayout(alignment: .top, spacing: VPSpace.normal))
            layout {
                if let poster = pick.preview.posterURL {
                    SecureAsyncArtworkImage(url: poster, maximumPixelSize: 360) { phase in
                        Color.clear.overlay {
                            phase.image?.resizable().aspectRatio(contentMode: .fit)
                        }
                    }
                    .frame(width: 88, height: 132)
                    .clipShape(.rect(cornerRadius: VPRadius.control))
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text(pick.preview.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Text([pick.preview.type.displayName, pick.preview.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    Text(pick.reason).foregroundStyle(VPColor.textSecondary).fixedSize(horizontal: false, vertical: true)
                    Button("Details", systemImage: "info.circle", action: onDetails)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityLabel("Details for \(pick.preview.title)")
                }
            }
        }
    }
}
