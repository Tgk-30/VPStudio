import SwiftUI

enum LibraryFolderBrowserPolicy {
    struct Place: Identifiable, Equatable {
        let folderID: String?
        let title: String
        let parentPath: String?
        let systemImage: String

        var id: String? { folderID }
        var path: String { parentPath.map { "\($0) › \(title)" } ?? title }
    }

    static let all = Place(folderID: nil, title: "All titles", parentPath: nil, systemImage: "square.grid.2x2")

    static func place(for folder: LibraryFolder, parentPath: String?) -> Place {
        if folder.isSystem && folder.folderKind == .systemRoot {
            return .init(folderID: folder.id, title: LibraryFolderLabelPolicy.topLevelTitle,
                         parentPath: nil, systemImage: "tray")
        }
        return .init(folderID: folder.id, title: folder.name, parentPath: parentPath, systemImage: "folder")
    }

    static func places(root: LibraryFolder?, orderedFolders: [LibraryFolder], paths: [String: String]) -> [Place] {
        var places = [all]
        if let root {
            places.append(place(for: root, parentPath: nil))
        }
        places += orderedFolders.map { folder in
            place(for: folder, parentPath: folder.parentId.flatMap { id in
                id == root?.id ? nil : paths[id]
            })
        }
        return places
    }

    static func matching(_ places: [Place], query: String) -> [Place] {
        let words = query.prefix(LibraryTextFilter.maximumQueryLength).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return places }
        return places.filter { place in
            let path = place.path
            return words.allSatisfy { path.localizedStandardContains($0) }
        }
    }
}

struct LibraryFolderBrowser<Row: View>: View {
    let listName: String
    let places: [LibraryFolderBrowserPolicy.Place]
    @Binding var query: String
    let onDismiss: () -> Void
    @ViewBuilder let row: (LibraryFolderBrowserPolicy.Place) -> Row

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                Text(listName)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, VPSpace.roomy)
                searchField
                    .padding(.horizontal, VPSpace.roomy)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
                        if places.isEmpty {
                            VStack(alignment: .leading, spacing: VPSpace.snug) {
                                Label("No matching folders", systemImage: "folder")
                                    .font(.headline)
                                Text("Try a folder name or part of its path.")
                                    .foregroundStyle(.secondary)
                                Button("Clear Search") { query = "" }
                                    .buttonStyle(VPButtonStyle(kind: .secondary))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, VPSpace.normal)
                        }
                        ForEach(places, content: row)
                    }
                    .padding(.horizontal, VPSpace.roomy)
                    .padding(.bottom, VPSpace.roomy)
                }
            }
            .padding(.top, VPSpace.normal)
            .navigationTitle("Folders")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDismiss).buttonStyle(VPBarButtonStyle(isText: true))
                        .accessibilityIdentifier("library.folderBrowser.done")
                }
            }
        }
        .frame(minWidth: 360, idealWidth: 530, minHeight: 300, idealHeight: 510)
    }

    private var searchField: some View {
        HStack(spacing: VPSpace.normal) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField("Find a folder", text: Binding(get: { query }, set: {
                query = String($0.prefix(LibraryTextFilter.maximumQueryLength))
            }), prompt: .fieldPrompt("Find a folder"))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .accessibilityIdentifier("library.folderBrowser.search")
                .accessibilityLabel("Find a folder")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Folder Search")
            }
        }
        .padding(.horizontal, VPSpace.normal)
        .frame(minHeight: VPSpace.minTapTarget)
        .background(.regularMaterial, in: VPPillShape())
    }
}
