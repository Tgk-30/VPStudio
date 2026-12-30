import SwiftUI

private enum CreditsLoad<Value> {
    case loading, loaded(Value), failed
}

/// One opened cast member. The press makes it and the cast section holds it, so SwiftUI is handed the
/// same object however often it asks for the page.
final class OpenCastMember: Hashable, Sendable {
    let person: TitleCastMember
    let catalog: any MetadataProvider

    init(person: TitleCastMember, catalog: any MetadataProvider) {
        self.person = person
        self.catalog = catalog
    }

    static func == (one: OpenCastMember, other: OpenCastMember) -> Bool { one === other }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// What the cast member's destination returns: one kept object and nothing else, and its closure
/// captures nothing. While SwiftUI is still building its comparison tables, a page with other values
/// (a protocol value, a stored setting) or a closure that captures one counts as changed on every
/// call. The title page and this page then set each other off, hundreds of times in one layout pass.
struct CastMemberPage: View {
    let opened: OpenCastMember

    init(opened: OpenCastMember) {
        self.opened = opened
        #if DEBUG
        Self.handedOver[opened.person.id, default: 0] &+= 1
        #endif
    }

    #if DEBUG
    /// Tests only: how often the destination handed over each person's page.
    @MainActor static var handedOver: [Int: Int] = [:]
    #endif

    var body: some View { PersonFilmographyView(person: opened.person, provider: opened.catalog) }
}

/// One title opened from a cast member's credits, or from another such title.
final class OpenCredit: Hashable, Sendable {
    let preview: MediaPreview
    let depth: Int

    init(preview: MediaPreview, depth: Int = 0) {
        self.preview = preview
        self.depth = depth
    }

    static func == (one: OpenCredit, other: OpenCredit) -> Bool { one === other }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// What a credit's destination returns, by the same rule as `CastMemberPage`.
struct OpenCreditPage: View {
    let opened: OpenCredit

    var body: some View { FilmographyCreditDetail(preview: opened.preview, depth: opened.depth) }
}

struct TitlePeopleSection: View {
    let tmdbId: Int
    let type: MediaType
    let configuration: MetadataProviderConfiguration
    let ratingVisit: TitleRatingVisit?
    /// The page's people catalog (DetailViewModel.peopleCatalog); nil shows no cast.
    let catalog: (any MetadataProvider)?

    private struct Request: Hashable {
        let retry: Int
        let visit: UUID?
    }

    @State private var cast: CreditsLoad<[TitleCastMember]> = .loading
    @State private var openedMember: OpenCastMember?
    @State private var retry = 0

    #if DEBUG
    /// Tests only: how often each title's cast section has worked out its body, by TMDB ID.
    @MainActor static var bodyEvaluations: [Int: Int] = [:]
    #endif

    var body: some View {
        #if DEBUG
        let _ = Self.bodyEvaluations[tmdbId, default: 0] &+= 1
        #endif
        Group {
            switch cast {
            case .loading:
                ProgressView("Loading cast…")
            case .loaded(let members):
                if !members.isEmpty {
                    TitleCastRail(members: members, onSelect: open)
                }
            case .failed:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Cast could not load").font(.headline)
                    Button("Retry Cast", systemImage: "arrow.clockwise") { retry += 1 }
                }
            }
        }
        .task(id: Request(retry: retry, visit: ratingVisit?.id)) {
            if case .loaded = cast, ratingVisit == nil || ratingVisit?.billing != nil { return }
            guard let provider = catalog, provider.supportsTitlePeople else {
                cast = .loaded([])
                return
            }
            if case .failed = cast { cast = .loading }
            do {
                let members: [TitleCastMember]
                if let ratingVisit {
                    members = try await ratingVisit.load(using: provider)
                } else {
                    members = try await provider.getTitleCast(tmdbId: tmdbId, type: type)
                }
                guard !Task.isCancelled else { return }
                cast = .loaded(members)
                #if DEBUG && targetEnvironment(simulator)
                if let person = members.first, FunctionalSimulatorQA.claimCastPlaybackAction("person") {
                    try await Task.sleep(for: .seconds(3))
                    open(person)
                }
                #endif
            } catch {
                guard !Task.isCancelled else { return }
                cast = .failed
            }
        }
        // Keep credits in the browser stack so the hosted player can cover the
        // whole route. A sheet stays in front even while its presenter is hidden.
        .navigationDestination(item: $openedMember) { CastMemberPage(opened: $0) }
    }

    private func open(_ person: TitleCastMember) {
        // A second press while the page slides in must not make a second page.
        guard let catalog, openedMember?.person != person else { return }
        openedMember = OpenCastMember(person: person, catalog: catalog)
    }
}

struct TitleCastRail: View {
    let members: [TitleCastMember]
    let onSelect: ((TitleCastMember) -> Void)?
    @State private var search: String?

    init(members: [TitleCastMember], onSelect: ((TitleCastMember) -> Void)? = nil) {
        self.members = members
        self.onSelect = onSelect
    }

    var body: some View {
        TitleCastBrowser(members: members, onSelect: onSelect, search: $search)
    }
}

struct TitleCastBrowser: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let members: [TitleCastMember]
    let onSelect: ((TitleCastMember) -> Void)?
    @Binding var search: String?

    // SwiftUI can still read and write the field during collapse. An
    // unwrapped optional binding traps if the directory has just closed.
    var searchText: Binding<String> {
        Binding(get: { search ?? "" }, set: { if search != nil { search = $0 } })
    }

    static func matches(in members: [TitleCastMember], text: String) -> [TitleCastMember] {
        let words = text.split(whereSeparator: \.isWhitespace)
        return members.filter { person in
            words.allSatisfy { person.name.localizedStandardContains(String($0))
                || person.character?.localizedStandardContains(String($0)) == true }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { castTitle; Spacer(minLength: 12); directoryLink }
                VStack(alignment: .leading, spacing: 8) { castTitle; directoryLink }
            }
            if let search {
                HStack(spacing: VPSpace.snug) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Name or character", text: searchText, prompt: .fieldPrompt("Name or character"))
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("detail.cast.search")
                    if !search.isEmpty {
                        Button("Clear search", systemImage: "xmark.circle.fill") { searchText.wrappedValue = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(VPButtonStyle(kind: .icon))
                    }
                }
                .padding(.horizontal, VPSpace.normal)
                .frame(minHeight: VPSpace.minTapTarget)
                .background(VPColor.neutral.opacity(0.06), in: .rect(cornerRadius: VPRadius.control))
                let results = Self.matches(in: members, text: search)
                if results.isEmpty {
                    Text("No matching cast or characters").foregroundStyle(.secondary)
                } else {
                    list(results)
                }
            } else if dynamicTypeSize.isAccessibilitySize || members.count <= 3 {
                list(Array(members.prefix(3)))
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(members) { person in
                            TitleCastCard(person: person, horizontal: false, onSelect: onSelect)
                        }
                    }
                    .padding(4)
                }
                // Like the poster rows: cards run on to the window edge instead of
                // being cut at the section's margin.
                .scrollClipDisabled()
            }
        }
        .accessibilityIdentifier("detail.cast")
    }

    /// The same heading as every other row: title, then a quiet trailing link.
    private var castTitle: some View {
        Text("Cast")
            .font(TitleSectionHeading.font)
            .foregroundStyle(VPColor.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var directoryLink: some View {
        if search != nil || members.count > 3 {
            VPSeeAllLink(title: search == nil ? "See All" : "Show Less", showsChevron: search == nil,
                         accessibilityLabel: search == nil ? "See all \(members.count) cast members" : "Show less cast") {
                search = search == nil ? "" : nil
            }
            .fixedSize()
            .accessibilityHint(search == nil ? "Shows the cast list with search by name or character." : "Returns to the featured cast.")
            .accessibilityIdentifier("detail.cast.directory")
        }
    }

    private func list(_ people: [TitleCastMember]) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(people) { person in
                TitleCastCard(person: person, horizontal: true, onSelect: onSelect)
            }
        }
    }
}

/// Row headings on the title page match Home's rows (title 2, bold, no icon).
enum TitleSectionHeading {
    static let font = Font.system(.title2).weight(.bold)
}

struct TitleCastCard: View {
    let person: TitleCastMember
    let horizontal: Bool
    let onSelect: ((TitleCastMember) -> Void)?

    var body: some View {
        if let onSelect {
            Button { onSelect(person) } label: {
                credit
                    .padding(10)
                    // Rail cards sit on the page like posters; list rows keep their tile.
                    .background(horizontal ? VPColor.neutral.opacity(0.06) : .clear, in: .rect(cornerRadius: VPRadius.control))
                    .contentShape(.rect(cornerRadius: VPRadius.control))
            }
            .buttonStyle(.plain)
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            .accessibilityLabel(Text(person.name))
            .accessibilityValue(Text(person.character ?? ""))
            .accessibilityHint("Shows movies and series credited to this person.")
            .accessibilityIdentifier("detail.cast.person.\(person.id)")
        } else {
            // Server Mode has billing but no person endpoint.
            credit.accessibilityElement(children: .combine)
                .accessibilityIdentifier("detail.cast.credit.\(person.id)")
        }
    }

    private var credit: some View {
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 14))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return layout {
            CreditsArtwork(url: person.profileURL, symbol: "person.fill", width: horizontal ? 56 : 128,
                           height: horizontal ? 72 : 144, name: person.name)
            Group {
            if horizontal {
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).font(.headline)
                    if let character = person.character {
                        Text(character).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } else {
                TitleCastCardText(name: person.name, character: person.character)
            }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: horizontal ? nil : 128, alignment: .leading)
        .frame(minHeight: VPSpace.minTapTarget)
    }
}

/// A rail card's name and role. Every card is as tall as two name lines and
/// two role lines; the role follows the name directly and any spare room falls
/// below it, not between them.
struct TitleCastCardText: View {
    let name: String
    let character: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "X\nX").font(.headline)
                Text(verbatim: "X\nX").font(.subheadline)
            }
            .hidden()
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline).lineLimit(2)
                if let character {
                    Text(character).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}

enum FilmographyPolicy {
    enum Category: String, CaseIterable, Sendable {
        case all = "All Titles", movie = "Movies", series = "TV Shows"

        func includes(_ title: MediaPreview) -> Bool {
            switch self {
            case .all: true
            case .movie: title.type == .movie
            case .series: title.type == .series
            }
        }
    }

    enum Order: String, CaseIterable, Sendable {
        case credits = "Credit order", newest = "Newest first", title = "Title A–Z"
    }

    static func visibleCredits(_ titles: [MediaPreview], category: Category, order: Order, text: String) -> [MediaPreview] {
        let query = LibraryTextFilter.Query(text)
        let matches = titles.filter { category.includes($0) && query.matches($0) }
        switch order {
        case .credits: return matches
        case .newest: return matches.sorted { ($0.year ?? Int.min) > ($1.year ?? Int.min) }
        case .title: return matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    static func matchedOriginalTitle(for title: MediaPreview, query: LibraryTextFilter.Query) -> String? {
        guard title.catalogOriginalTitle != nil, case .original(let original) = query.match(title) else { return nil }
        return original
    }
}

/// A cast member's page (journey J21): the app's page background and bar, the
/// name once (in the bar) with the photo and role below it, and the filmography as
/// the poster grid Search uses, under one row of equal-height filter and sort controls.
struct PersonFilmographyView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(VPDesignFlags.useObsidianGlassKey) private var useObsidianGlass = true
    let person: TitleCastMember
    let provider: any MetadataProvider

    @State private var filmography: CreditsLoad<[MediaPreview]> = .loading
    @State private var openedCredit: OpenCredit?
    @State private var category: FilmographyPolicy.Category = .all
    @State private var order: FilmographyPolicy.Order = .credits
    @State private var query = ""
    @State private var retry = 0

    #if DEBUG
    /// Tests only: how often each person's page has worked out its body.
    @MainActor static var bodyEvaluations: [Int: Int] = [:]
    #endif

    var body: some View {
        #if DEBUG
        let _ = Self.bodyEvaluations[person.id, default: 0] &+= 1
        let _ = QARuntimeOptions.printsRedrawCauses ? Self._printChanges() : ()
        #endif
        ScrollView {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                let identityLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.normal))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: VPSpace.normal))
                identityLayout {
                    CreditsArtwork(url: person.profileURL, symbol: "person.fill", width: 92, height: 108)
                        .accessibilityHidden(true)
                    if let character = person.character, !character.isEmpty {
                        Text(character)
                            .font(VPFont.body)
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Role: \(character)")
                    }
                }
                Text("Filmography")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                switch filmography {
                case .loading:
                    ProgressView("Loading credits…")
                case .failed:
                    Text("Credits could not load.").foregroundStyle(.secondary)
                    Button("Retry Credits", systemImage: "arrow.clockwise") { retry += 1 }
                case .loaded(let items):
                    creditsList(items)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(VPSpace.roomy)
        }
        .background {
            if useObsidianGlass {
                VPBackground(suppressesMaterial: true)
            } else {
                VPMenuBackground().ignoresSafeArea()
            }
        }
        .modifier(VPNavigationTitleModifier(title: person.name, replacesBackButton: true))
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .navigationDestination(item: $openedCredit) { OpenCreditPage(opened: $0) }
        .task(id: retry) {
            if case .loaded = filmography { return }
            filmography = .loading
            do {
                let titles = try await provider.getPersonFilmography(tmdbId: person.id)
                guard !Task.isCancelled else { return }
                filmography = .loaded(titles)
                #if DEBUG && targetEnvironment(simulator)
                if FunctionalSimulatorQA.claimCastPlaybackAction("credit") {
                    if FunctionalSimulatorQA.verifiesFilmographyRefinement {
                        try await exerciseFilmographyRefinement(titles)
                    } else if let title = titles.first {
                        try await Task.sleep(for: .seconds(7))
                        open(title)
                    }
                }
                #endif
            } catch {
                guard !Task.isCancelled else { return }
                filmography = .failed
            }
        }
    }

    private func open(_ title: MediaPreview) {
        guard openedCredit?.preview != title else { return }
        openedCredit = OpenCredit(preview: title)
    }

    @ViewBuilder
    private func creditsList(_ items: [MediaPreview]) -> some View {
        if items.isEmpty {
            Text("No movie or TV credits were found.").foregroundStyle(.secondary)
        } else {
            let filtered = FilmographyPolicy.visibleCredits(items, category: category, order: order, text: query)
            let titleQuery = LibraryTextFilter.Query(query)
            filmographyControls
            Text(filtered.count == 1 ? "1 of \(items.count) credits shown" : "\(filtered.count) of \(items.count) credits shown")
                .font(VPFont.captionEmph)
                .foregroundStyle(VPColor.textSecondary)
                .accessibilityIdentifier("filmography.result-count")
            if filtered.isEmpty {
                ContentUnavailableView {
                    Label(query.isEmpty ? "No credits in this category" : "No matching credits", systemImage: "magnifyingglass")
                } description: {
                    Text("Try another title, release year, or category.")
                } actions: {
                    Button("Clear Filters") {
                        query = ""
                        category = .all
                    }
                }
            }
            // The poster grid Search uses (SearchResultsGrid's columns and MediaCardView).
            LazyVGrid(columns: posterColumns, alignment: .leading, spacing: VPAppearanceStore.shared.preferences.density.spacing) {
                ForEach(filtered) { title in
                    VStack(alignment: .leading, spacing: 4) {
                        Button { open(title) } label: {
                            MediaCardView(item: title)
                        }
                        .buttonStyle(.plain)
                        .contentShape(.interaction, Rectangle())
                        .accessibilityHint("Opens title details.")
                        .accessibilityIdentifier("filmography.credit.\(title.id)")
                        if let original = FilmographyPolicy.matchedOriginalTitle(for: title, query: titleQuery) {
                            Text("Original title: \(original)")
                                .font(.caption).foregroundStyle(VPColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .limitArtworkDemandToScrollViewport()
                }
            }
        }
    }

    private var posterColumns: [GridItem] {
        let preferences = VPAppearanceStore.shared.preferences
        return [GridItem(.adaptive(minimum: preferences.posterSize.width(accessibilitySize: dynamicTypeSize.isAccessibilitySize) + 4),
                         spacing: preferences.density.spacing, alignment: .topLeading)]
    }

    /// Search, category and sort in one row of equal-height (60 pt) controls; the
    /// field moves above the chips only when the row cannot fit.
    private var filmographyControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.snug) {
                filmographySearchField.frame(minWidth: 280)
                filmographyChoices
            }
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                filmographySearchField
                HStack(spacing: VPSpace.snug) { filmographyChoices }
            }
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                filmographySearchField
                FlowLayout(spacing: VPSpace.snug) { filmographyChoices }
            }
        }
    }

    private var filmographySearchField: some View {
            HStack(spacing: VPSpace.snug) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityHidden(true)
                TextField("Find a title or year", text: $query, prompt: .fieldPrompt("Find a title or year"))
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("filmography.search")
                if !query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(VPButtonStyle(kind: .icon))
                }
            }
            .padding(.horizontal, VPSpace.normal)
            .frame(height: VPSpace.minTapTarget)
            .background(VPColor.neutral.opacity(0.06), in: .rect(cornerRadius: VPRadius.control))
    }

    @ViewBuilder
    private var filmographyChoices: some View {
        ForEach(FilmographyPolicy.Category.allCases, id: \.self) { choice in
            Button(choice.rawValue) { category = choice }
                .buttonStyle(VPButtonStyle(kind: category == choice ? .selected : .secondary))
                .frame(height: VPSpace.minTapTarget)
                .accessibilityAddTraits(category == choice ? [.isSelected] : [])
        }
        Menu {
            Picker("Sort credits", selection: $order) {
                ForEach(FilmographyPolicy.Order.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
        } label: {
            Label(order.rawValue, systemImage: "arrow.up.arrow.down")
                .padding(.horizontal, VPSpace.roomy)
                .frame(height: VPSpace.minTapTarget)
                .background(VPColor.neutral.opacity(0.10), in: .rect(cornerRadius: VPRadius.control))
                .contentShape(.rect(cornerRadius: VPRadius.control))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Sort credits")
        .accessibilityValue(order.rawValue)
        .accessibilityIdentifier("filmography.order")
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseFilmographyRefinement(_ items: [MediaPreview]) async throws {
        let directory = URL.documentsDirectory.appending(path: "QA", directoryHint: .isDirectory)
        func wait(_ marker: String) async throws {
            let deadline = ContinuousClock.now + .seconds(22)
            let file = directory.appending(path: marker)
            while !FileManager.default.fileExists(atPath: file.path) {
                guard ContinuousClock.now < deadline else { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(50))
            }
            try Task.checkCancellation()
        }
        category = .movie
        order = .newest
        query = "no such credit"
        PlaybackTrace.emit("QA filmography no matching credits")
        try await wait("find-filmography-credit")
        query = "oppen 2023"
        let visible = FilmographyPolicy.visibleCredits(items, category: category, order: order, text: query)
        guard visible.count == 1, let credit = visible.first, credit.id == FunctionalSimulatorQA.castPlaybackTitleID else { return }
        PlaybackTrace.emit("QA filmography exact refined credit")
        try await wait("open-filmography-credit")
        open(credit)
    }
    #endif

}

struct FilmographyCreditRow: View {
    let title: MediaPreview
    let matchedOriginalTitle: String?
    let open: () -> Void

    private var facts: String {
        let kind = title.type == .movie ? "Movie" : "TV Show"
        return title.year.map { "\(kind) · \($0)" } ?? kind
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                CreditsArtwork(url: title.posterURL, symbol: "film",
                               width: 52, height: 78, fallbackURL: title.backdropURL)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.title).font(.headline)
                    Text(facts).font(.subheadline).foregroundStyle(.secondary)
                    if let matchedOriginalTitle {
                        Text("Original title: \(matchedOriginalTitle)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(10)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(VPColor.neutral.opacity(0.06), in: .rect(cornerRadius: VPRadius.control))
            .contentShape(.rect(cornerRadius: VPRadius.control))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens title details.")
    }
}

private struct FilmographyCreditDetail: View {
    let preview: MediaPreview
    var depth = 0
    @State private var openedRelated: OpenCredit?

    var body: some View {
        DetailView(
            preview: preview,
            onSelectRelatedTitle: { title in
                guard openedRelated?.preview != title else { return }
                openedRelated = OpenCredit(preview: title, depth: depth + 1)
            },
            // No onBack: the page's own Back button leaves this page.
            showsRelatedTitles: depth < RelatedTitleNavigation.maximumDepth
        )
        .navigationDestination(item: $openedRelated) { OpenCreditPage(opened: $0) }
        #if DEBUG && targetEnvironment(simulator)
        .modifier(FilmographyCreditBackQA(titleID: preview.id))
        #endif
    }
}

#if DEBUG && targetEnvironment(simulator)
private struct FilmographyCreditBackQA: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let titleID: String

    func body(content: Content) -> some View {
        content.task {
            guard titleID == FunctionalSimulatorQA.castPlaybackTitleID,
                  FunctionalSimulatorQA.claimCastPlaybackAction("back") else { return }
            var seenPlayer = false
            for _ in 0..<220 {
                if appState.activePlayerSession != nil {
                    seenPlayer = true
                } else if seenPlayer, !appState.isPlayerSessionClosing(nil) {
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    guard !Task.isCancelled, appState.activePlayerSession == nil else { return }
                    dismiss()
                    PlaybackTrace.emit("QA cast Back from credit")
                    return
                }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }
}
#endif

private struct CreditsArtwork: View {
    let url: URL?
    let symbol: String
    let width: CGFloat
    let height: CGFloat
    var fallbackURL: URL? = nil
    var name: String? = nil

    var body: some View {
        SecureAsyncArtworkImage(url: url ?? fallbackURL, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize) { phase in
            if case .failure = phase, let url, let fallbackURL, fallbackURL != url {
                SecureAsyncArtworkImage(url: fallbackURL, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize) { fallback in
                    artwork(fallback, contentMode: .fit)
                }
            } else {
                artwork(phase, contentMode: url == nil ? .fit : .fill)
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: VPRadius.chip))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func artwork(_ phase: AsyncImagePhase, contentMode: ContentMode) -> some View {
        if case .success(let image) = phase {
            image.resizable().aspectRatio(contentMode: contentMode)
        } else {
            ZStack {
                Rectangle().fill(VPColor.neutral.opacity(0.09))
                if let name {
                    let parts = name.split(whereSeparator: \.isWhitespace)
                    let initials = [parts.first, parts.count > 1 ? parts.last : nil].compactMap { $0?.first }
                    Text(String(initials).uppercased())
                        .font(.system(size: width * 0.32, weight: .medium, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
                }
            }
        }
    }
}
