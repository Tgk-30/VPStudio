import SwiftUI

struct DiscoverCollectionFiltersSheet: View {
    let model: DiscoverCollectionViewModel
    let kind: DiscoverCatalogKind
    let onApply: (DiscoverCollectionFilterDraft) -> Void
    let onSettings: () -> Void
    @State private var draft: DiscoverCollectionFilterDraft
    @State private var validationError: String?

    init(model: DiscoverCollectionViewModel, kind: DiscoverCatalogKind,
         onApply: @escaping (DiscoverCollectionFilterDraft) -> Void, onSettings: @escaping () -> Void) {
        self.model = model
        self.kind = kind
        self.onApply = onApply
        self.onSettings = onSettings
        _draft = State(initialValue: model.appliedFilters ?? DiscoverCollectionFilterDraft(type: kind.mediaType))
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.supportsFilters {
                    filterForm
                } else {
                    ContentUnavailableView {
                        Label("Connect a live catalog", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("Advanced collection filters need a supported live catalog, such as TMDB. Your featured collections remain available without it.")
                    } actions: {
                        VPDismissButton("Open Settings") { dismiss in dismiss(); onSettings() }
                    }
                }
            }
            .navigationTitle("Collection Filters")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Cancel").buttonStyle(VPBarButtonStyle(isText: true)).accessibilityIdentifier("discover.collection.filters.cancel")
                }
                if model.supportsFilters {
                    ToolbarItem(placement: .confirmationAction) {
                        VPDismissButton("Apply") { dismiss in
                            do {
                                let normalized = try draft.normalized()
                                onApply(normalized)
                                dismiss()
                            } catch { validationError = error.localizedDescription }
                        }.buttonStyle(VPBarButtonStyle(isText: true))
                        .accessibilityIdentifier("discover.collection.filters.apply")
                    }
                }
            }
        }
        .frame(width: 640, height: 760)
        .task(id: draft.type) { await model.loadGenres(type: draft.type) }
        .onChange(of: draft.type) { _, type in
            draft.genreIDs = []
            if type == .series { draft.maximumRuntime = nil }
        }
    }

    private var filterForm: some View {
        Form {
            Section {
                Text("Applying filters browses your profile's catalog, not just this collection. Clear filters to return to \(model.collectionTitle).")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let validationError {
                Section { Text(validationError).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            }
            Section("Type and order") {
                if model.allowsSeries {
                    Picker("Type", selection: $draft.type) {
                        Text("Movies").tag(MediaType.movie)
                        Text("TV Shows").tag(MediaType.series)
                    }
                } else {
                    LabeledContent("Type", value: "Movies")
                }
                Picker("Sort by", selection: $draft.sort) {
                    ForEach(DiscoverFilters.SortOption.allCases, id: \.rawValue) { sort in
                        Text(sort.displayName).tag(sort)
                    }
                }
            }
            genreSection
            Section {
                VPSettingsField("From year") {
                    TextField("", value: $draft.yearFrom, format: .number.grouping(.never)).vpSettingsFieldSurface()
                        .accessibilityIdentifier("discover.collection.filters.year-from")
                }
                VPSettingsField("Through year") {
                    TextField("", value: $draft.yearTo, format: .number.grouping(.never)).vpSettingsFieldSurface()
                        .accessibilityIdentifier("discover.collection.filters.year-to")
                }
            } header: { Text("Release years") } footer: {
                Text("Leave either bound blank for any year. Inverted bounds are put in chronological order when applied.")
            }
            Section {
                Picker("Minimum catalog rating", selection: $draft.minimumRating) {
                    Text("Any").tag(nil as Double?)
                    ForEach(5...9, id: \.self) { rating in Text("\(rating)+").tag(Double(rating) as Double?) }
                }
                Picker("Minimum votes", selection: $draft.minimumVotes) {
                    Text("Any").tag(nil as Int?)
                    ForEach([100, 500, 1_000], id: \.self) { votes in Text("\(votes.formatted())+").tag(votes as Int?) }
                }
            } header: { Text("Catalog rating") } footer: {
                Text("Rating filters and order use the catalog's ratings. IMDb badges are separate. A rating threshold uses at least 50 catalog votes unless you choose a vote floor.")
            }
            if draft.type == .movie {
                Section("Movie length") {
                    Picker("Maximum runtime", selection: $draft.maximumRuntime) {
                        Text("Any").tag(nil as Int?)
                        ForEach([90, 120, 150], id: \.self) { minutes in Text("\(minutes) minutes").tag(minutes as Int?) }
                    }
                }
            }
            Section("Original language") {
                Picker("Language", selection: $draft.originalLanguage) {
                    Text("Any").tag(nil as String?)
                    ForEach(DiscoverCollectionFilterDraft.languages, id: \.code) { language in
                        Text(language.title).tag(language.code as String?)
                    }
                }
            }
            Section {
                Button("Reset draft") { draft = DiscoverCollectionFilterDraft(type: kind.mediaType); validationError = nil }
                    .accessibilityIdentifier("discover.collection.filters.reset")
            }
        }
    }

    private var genreSection: some View {
        Section {
            if model.isLoadingGenres { ProgressView("Loading genres…") }
            if let error = model.genreError {
                Text(error).font(.subheadline).foregroundStyle(.secondary)
                Button("Retry genres") { Task { await model.loadGenres(type: draft.type) } }
            } else if !model.isLoadingGenres && model.genres.isEmpty {
                Text("This catalog returned no genres. Other filters are still available.").foregroundStyle(.secondary)
            }
            ForEach(model.genres) { genre in
                Toggle(genre.name, isOn: Binding(
                    get: { draft.genreIDs.contains(genre.id) },
                    set: { selected in
                        if selected { draft.genreIDs.insert(genre.id) } else { draft.genreIDs.remove(genre.id) }
                    }
                ))
                .accessibilityIdentifier("discover.collection.filters.genre.\(genre.id)")
            }
        } header: { Text("Genres") } footer: { Text("Choose one or more. Titles must match every selected genre.") }
    }
}
