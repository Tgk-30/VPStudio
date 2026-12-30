#if os(visionOS)
import SwiftUI

struct RoomSubtitleResultPage {
    let results: SubtitleCatalogResults<ImmersiveSubtitleCatalog.Result>
    let rows: ArraySlice<ImmersiveSubtitleCatalog.Result>
    let index: Int
    let count: Int

    init(_ source: [ImmersiveSubtitleCatalog.Result], filter: SubtitleCatalogFilter, page: Int, usesLargeText: Bool) {
        results = SubtitleCatalogResults(source, filter: filter, role: \.role)
        let capacity = usesLargeText ? 1 : 2
        count = max(1, (results.rows.count + capacity - 1) / capacity)
        index = min(max(page, 0), count - 1)
        rows = results.rows.dropFirst(index * capacity).prefix(capacity)
    }
}

struct ImmersiveSubtitleCatalogView: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var choosingLanguage = false
    @State private var languageGroup: SubtitleCatalogLanguage.Group?
    @State private var languagePage = 0
    @State private var isEditingTitle = false
    @State private var titleDraft = ""
    @State private var page = 0
    @State private var filter: SubtitleCatalogFilter = .all
    let snapshot: ImmersiveSubtitleCatalog.Snapshot
    let onAction: (ImmersiveSubtitleCatalog.Action) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isEditingTitle, let title = snapshot.searchTitle, snapshot.scope != nil,
               snapshot.pendingSearch == nil, snapshot.pendingDownload == nil {
                RoomSubtitleTitleEditor(draft: $titleDraft, originalTitle: title.original, provider: snapshot.provider,
                    onSearch: {
                        if onAction(.searchTitle($0)) { isEditingTitle = false }
                    }, onCancel: { isEditingTitle = false })
            } else if choosingLanguage, snapshot.scope != nil, snapshot.pendingSearch == nil, snapshot.pendingDownload == nil {
                RoomSubtitleLanguageChoices(selection: snapshot.language, group: languageGroup, page: languagePage,
                    onGroup: { languageGroup = $0; languagePage = 0 }, onPage: { languagePage = $0 }, onSelect: {
                        _ = onAction(.chooseLanguage($0))
                        choosingLanguage = false
                    }, onCancel: { choosingLanguage = false })
            } else if let scope = snapshot.scope {
                Text(scope).font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(snapshot.provider.label).font(.caption)
                    .foregroundStyle(.secondary)
                if let download = snapshot.pendingDownload {
                    pending("Downloading subtitle…", button: "Cancel Download", action: .cancelDownload(download))
                } else if let search = snapshot.pendingSearch {
                    pending("Searching subtitles…", button: "Cancel Search", action: .cancelSearch(search))
                } else {
                    if !snapshot.didSearch, let notice = snapshot.automaticNotice {
                        PlayerAutomaticSubtitleNotice(message: notice)
                    }
                    searchControls
                    if let title = snapshot.searchTitle {
                        button("Edit Search Title", icon: "pencil") {
                            titleDraft = title.current
                            isEditingTitle = true
                        }
                        .accessibilityValue(title.current)
                        .accessibilityIdentifier("player.room.subtitles.editTitle")
                        if title.current != title.original {
                            Text("Search title: \(title.current)")
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    results
                }
            } else {
                Text(snapshot.unavailableMessage).font(.callout)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: snapshot.resultID) { _, _ in
            filter = .all
            page = 0
        }
    }

    private var searchControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { searchButtons }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) { searchButtons }
        }
    }

    @ViewBuilder private var searchButtons: some View {
        Button {
            choosingLanguage = true
            languageGroup = nil
            languagePage = 0
        } label: {
            Label(snapshot.language.label, systemImage: "globe")
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .modifier(RoomSubtitleCatalogButton())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("Search language")
        .accessibilityValue(snapshot.language.label)
        .accessibilityIdentifier("player.room.subtitles.language")
        button("Search", icon: "magnifyingglass") { _ = onAction(.search) }
            .accessibilityIdentifier("player.room.subtitles.search")
    }

    @ViewBuilder private var results: some View {
        if let message = snapshot.message {
            Text(message).font(.callout)
                .foregroundStyle(snapshot.results.isEmpty ? Color.secondary : .orange)
                .fixedSize(horizontal: false, vertical: true)
        } else if snapshot.didSearch, snapshot.results.isEmpty {
            Text("No subtitles found for this search.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if let resultID = snapshot.resultID, !snapshot.results.isEmpty {
            let current = RoomSubtitleResultPage(snapshot.results, filter: filter, page: page,
                usesLargeText: textSize.isAccessibilitySize)
            SubtitleCatalogFilterBar(results: current.results) {
                filter = $0
                page = 0
            }
            ForEach(current.rows) { row in
                Button { _ = onAction(.download(resultID: resultID, rowID: row.id)) } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.name).font(.callout.weight(.medium)).lineLimit(2)
                                .truncationMode(.middle)
                            Text(row.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.down.circle").accessibilityHidden(true)
                    }
                    .modifier(RoomSubtitleCatalogButton())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityHint("Loads and selects this subtitle")
            }
            if current.count > 1 {
                RoomSubtitlePager(index: current.index, count: current.count, isLanguagePicker: false) { page = $0 }
            }
        }
    }

    private func pending(_ title: LocalizedStringKey, button label: LocalizedStringKey,
                         action: ImmersiveSubtitleCatalog.Action) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            button(label, icon: "xmark") { _ = onAction(action) }
        }
    }

    @ViewBuilder private func button(_ title: LocalizedStringKey, icon: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let icon { Label(title, systemImage: icon) }
                else { Text(title) }
            }
            .font(.callout.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(RoomSubtitleCatalogButton())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }
}

struct RoomSubtitleTitleEditor: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var draft: String
    let originalTitle: String
    let provider: SubtitleCatalogProvider
    let onSearch: (String) -> Void
    let onCancel: () -> Void

    private var validTitle: String? { SubtitleCatalogLookup.normalizedManualTitle(draft) }

    var body: some View {
        let actions = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(spacing: VPSpace.tight))
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Search Title").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Try another spelling on \(provider.label). Only the search title changes.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Enter a title", text: $draft)
                .textFieldStyle(.roundedBorder)
                .disableAutomaticTextEntryAdjustments()
                .frame(minHeight: VPSpace.minTapTarget)
                .submitLabel(.search)
                .onSubmit(submit)
                .accessibilityLabel("Search title")
                .accessibilityIdentifier("player.room.subtitles.title")
            if !draft.isEmpty, validTitle == nil {
                Text("Enter a title, not a link or path.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !originalTitle.isEmpty, draft != originalTitle {
                Button("Use Original Title") { draft = originalTitle }
                    .buttonStyle(VPButtonStyle(kind: .tertiary))
            }
            actions {
                Button(action: submit) { Label("Search", systemImage: "magnifyingglass") }
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .disabled(validTitle == nil)
                    .accessibilityIdentifier("player.room.subtitles.searchCorrectedTitle")
                Button("Cancel", action: onCancel)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func submit() {
        if let validTitle { onSearch(validTitle) }
    }
}

struct RoomSubtitleLanguagePage {
    let rows: ArraySlice<SubtitleCatalogLanguage>
    let index: Int
    let count: Int

    init(group: SubtitleCatalogLanguage.Group, index: Int, usesLargeText: Bool) {
        let capacity = usesLargeText ? 2 : 4
        let choices = group.choices
        count = max(1, (choices.count + capacity - 1) / capacity)
        self.index = min(max(index, 0), count - 1)
        rows = choices.dropFirst(self.index * capacity).prefix(capacity)
    }
}

struct RoomSubtitleLanguageChoices: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let selection: SubtitleCatalogLanguage
    let group: SubtitleCatalogLanguage.Group?
    let page: Int
    let onGroup: (SubtitleCatalogLanguage.Group?) -> Void
    let onPage: (Int) -> Void
    let onSelect: (SubtitleCatalogLanguage) -> Void
    let onCancel: () -> Void

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: VPSpace.tight), count: textSize.isAccessibilitySize ? 1 : 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(group?.label ?? "Search Language")
                .font(.headline).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if let group {
                let page = RoomSubtitleLanguagePage(group: group, index: page, usesLargeText: textSize.isAccessibilitySize)
                LazyVGrid(columns: columns, spacing: VPSpace.tight) {
                    ForEach(page.rows) { choice in language(choice) }
                }
                if page.count > 1 {
                    RoomSubtitlePager(index: page.index, count: page.count, isLanguagePicker: true, onPage: onPage)
                }
                choiceButton("All Language Groups", icon: "chevron.up") { onGroup(nil) }
            } else {
                Text("Changes only this search.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                language(.preferred)
                LazyVGrid(columns: columns, spacing: VPSpace.tight) {
                    ForEach(SubtitleCatalogLanguage.Group.allCases) { group in
                        choiceButton(group.label, icon: nil) { onGroup(group) }
                            .accessibilityIdentifier("player.room.subtitles.language.group.\(group.id)")
                    }
                }
                choiceButton("Cancel", icon: "xmark", action: onCancel)
            }
        }
    }

    private func language(_ choice: SubtitleCatalogLanguage) -> some View {
        choiceButton(choice.label, icon: selection == choice ? "checkmark" : nil) { onSelect(choice) }
            .accessibilityAddTraits(selection == choice ? .isSelected : [])
            .accessibilityIdentifier("player.room.subtitles.language.\(choice.id)")
    }

    private func choiceButton(_ title: String, icon: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let icon { Label(title, systemImage: icon) }
                else { Text(title) }
            }
            .font(.callout.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(RoomSubtitleCatalogButton())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }
}

private struct RoomSubtitlePager: View {
    let index: Int
    let count: Int
    let isLanguagePicker: Bool
    let onPage: (Int) -> Void

    var body: some View {
        HStack(spacing: VPSpace.tight) {
            pageButton(isLanguagePicker ? "Previous languages" : "Previous results", icon: "chevron.left", page: index - 1)
                .disabled(index == 0)
            Spacer(minLength: 0)
            Text("\(index + 1) of \(count)").font(.caption.monospacedDigit())
                .accessibilityLabel("\(isLanguagePicker ? "Language" : "Result") page \(index + 1) of \(count)")
            Spacer(minLength: 0)
            pageButton(isLanguagePicker ? "Next languages" : "Next results", icon: "chevron.right", page: index + 1)
                .disabled(index == count - 1)
        }
    }

    private func pageButton(_ label: String, icon: String, page: Int) -> some View {
        Button { onPage(page) } label: {
            Image(systemName: icon).modifier(RoomSubtitleCatalogButton())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .frame(width: VPSpace.minTapTarget)
        .accessibilityLabel(label)
    }
}

private struct RoomSubtitleCatalogButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
    }
}
#endif
