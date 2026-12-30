import SwiftUI

struct LibraryFolderOrderDraft: Equatable, Sendable {
    enum Direction: Int { case earlier = -1, later = 1 }

    let originalIDs: [String]
    private(set) var ids: [String]

    init(ids: [String]) {
        originalIDs = ids
        self.ids = ids
    }

    var isChanged: Bool { ids != originalIDs }

    func canMove(_ id: String, _ direction: Direction) -> Bool {
        guard let index = ids.firstIndex(of: id) else { return false }
        return ids.indices.contains(index + direction.rawValue)
    }

    mutating func move(_ id: String, _ direction: Direction) {
        guard let index = ids.firstIndex(of: id) else { return }
        let destination = index + direction.rawValue
        guard ids.indices.contains(destination) else { return }
        ids.swapAt(index, destination)
    }
}

struct LibraryFolderOrderRow: Identifiable, Sendable {
    let id: String
    let path: String
}

struct LibraryFolderOrderSheet: View {
    let listName: String
    let rows: [LibraryFolderOrderRow]
    let onSave: ([String]) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LibraryFolderOrderDraft
    @State private var saveTask: Task<Void, Never>?
    @State private var error: String?

    init(listName: String, rows: [LibraryFolderOrderRow], onSave: @escaping ([String]) async -> String?) {
        self.listName = listName
        self.rows = rows
        self.onSave = onSave
        _draft = State(initialValue: .init(ids: rows.map(\.id)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LibraryFolderOrderContent(listName: listName, rows: rows, draft: $draft,
                    error: error, isSaving: saveTask != nil)
                    .padding(24)
            }
            .navigationTitle("Reorder Folders")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Cancel").buttonStyle(VPBarButtonStyle(isText: true))
                        .disabled(saveTask != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTask == nil ? "Save Order" : "Saving…", action: save).buttonStyle(VPBarButtonStyle(isText: true))
                        .disabled(!draft.isChanged || saveTask != nil)
                        .accessibilityIdentifier("library.folderOrder.save")
                }
            }
        }
        .frame(minWidth: 380, minHeight: 300)
        .interactiveDismissDisabled(saveTask != nil)
        .onDisappear { saveTask?.cancel() }
    }

    private func save() {
        guard draft.isChanged, saveTask == nil else { return }
        let ids = draft.ids
        error = nil
        saveTask = Task {
            let failure = await onSave(ids)
            guard !Task.isCancelled else { return }
            saveTask = nil
            if let failure { error = failure }
            else { dismiss() }
        }
    }
}

struct LibraryFolderOrderContent: View {
    let listName: String
    let rows: [LibraryFolderOrderRow]
    @Binding var draft: LibraryFolderOrderDraft
    let error: String?
    let isSaving: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let paths = Dictionary(rows.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Text(listName).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text("Choose which folders appear first. This doesn’t move titles or change folder locations.")
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("library.folderOrder.error")
            }
            LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
                ForEach(draft.ids, id: \.self) { id in
                    if let path = paths[id] {
                        orderRow(id: id, path: path)
                    }
                }
            }
            .disabled(isSaving)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func orderRow(id: String, path: String) -> some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(alignment: .center, spacing: VPSpace.normal))
        let position = (draft.ids.firstIndex(of: id) ?? 0) + 1
        return layout {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(path)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Position \(position) of \(draft.ids.count)")
                    .font(.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            HStack(spacing: VPSpace.tight) {
                moveButton(id: id, path: path, direction: .earlier)
                moveButton(id: id, path: path, direction: .later)
            }
        }
        .padding(VPSpace.normal)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: VPRadius.card))
    }

    private func moveButton(id: String, path: String, direction: LibraryFolderOrderDraft.Direction) -> some View {
        let earlier = direction == .earlier
        let action = earlier ? "Move Earlier" : "Move Later"
        return Button {
            draft.move(id, direction)
        } label: {
            Label(action, systemImage: earlier ? "arrow.up" : "arrow.down")
                .labelStyle(.iconOnly)
                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered)
        .disabled(!draft.canMove(id, direction))
        .accessibilityLabel(earlier ? "Move \(path) earlier" : "Move \(path) later")
        .help(action)
    }
}
