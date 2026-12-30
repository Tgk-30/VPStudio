import SwiftUI

@MainActor
@Observable
final class YAWFServerLibraryModel {
    enum Phase: Equatable {
        case loading, ready(YAWFServerLibrary), failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var isSaving = false
    var notice: SettingsInlineNotice?
    @ObservationIgnored private var generation = UUID()

    var library: YAWFServerLibrary? {
        if case .ready(let library) = phase { library } else { nil }
    }

    func load(_ read: @Sendable () async throws -> YAWFServerLibrary) async {
        let id = UUID()
        generation = id
        if library == nil { phase = .loading }
        do {
            let value = try await read()
            guard generation == id, !Task.isCancelled else { return }
            phase = .ready(value)
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            phase = .failed(Self.message(error))
        }
    }

    /// One change at a time; an unknown result reloads instead of retrying.
    func change(success: String, _ write: @Sendable (YAWFServerLibrary) async throws -> YAWFServerLibrary,
                reload: @Sendable () async throws -> YAWFServerLibrary) async {
        guard !isSaving, let current = library else { return }
        isSaving = true
        notice = nil
        let id = generation
        defer { isSaving = false }
        do {
            let updated = try await write(current)
            guard generation == id, !Task.isCancelled else { return }
            phase = .ready(updated)
            notice = .success(success)
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            notice = .warning(Self.message(error))
            await load(reload)
        }
    }

    func invalidate() {
        generation = UUID()
        phase = .loading
        notice = nil
    }

    static func message(_ error: any Error) -> String {
        if let error = error as? YAWFServerLibraryError { return error.localizedDescription }
        switch error {
        case YAWFCatalogError.sessionExpired: return "Your YAWF sign-in expired. Sign in again in Settings → YAWF Stream."
        case YAWFCatalogError.connectionChanged: return "The YAWF connection changed. Reload to see this profile’s Library."
        case YAWFCatalogError.accessDenied: return "This profile can’t change the YAWF Library."
        case YAWFStreamError.notEnabled: return "Connect a YAWF Stream server in Settings to use its Library."
        default: return YAWFServerLibraryError.unavailable.localizedDescription
        }
    }
}

/// Library → More → YAWF Library.
struct YAWFServerLibraryView: View {
    @Environment(AppState.self) private var appState
    @State private var model = YAWFServerLibraryModel()
    @State private var selectedFolderID: String?
    @State private var revision = 0
    @VPConfirmation private var folderEdit: FolderEdit?
    @State private var folderName = ""
    @VPConfirmation private var deletingFolder: YAWFServerLibrary.Folder?
    @VPConfirmation private var removing: YAWFServerLibrary.Entry?
    @State private var openedTitle: MediaPreview?

    enum FolderEdit: Identifiable, Equatable {
        case create
        case rename(YAWFServerLibrary.Folder)
        var id: String { if case .rename(let folder) = self { folder.id } else { "create" } }
    }

    var body: some View {
        VPPageShell(title: "YAWF Library", subtitle: subtitle, suppressesBackgroundMaterial: true) {
            if let notice = model.notice { SettingsNoticeBanner(notice: notice) }
            switch model.phase {
            case .loading:
                ProgressView("Loading your YAWF Library…").frame(maxWidth: .infinity, minHeight: 160)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again", systemImage: "arrow.clockwise") { revision &+= 1 }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            case .ready(let library):
                content(library)
            }
        }
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Folder", systemImage: "folder.badge.plus") { folderName = ""; folderEdit = .create }.buttonStyle(VPBarButtonStyle())
                    .disabled(model.library == nil || model.isSaving)
                    .accessibilityIdentifier("yawf.library.newFolder")
            }
        }
        .task(id: revision) {
            guard !appState.isResettingAllData else { model.invalidate(); return }
            let client = appState.yawfStreamClient
            await model.load { try await client.serverLibrary() }
        }
        .vpConfirmationReplay($folderEdit)
        .alert(folderEdit == .create ? "New Folder" : "Rename Folder", isPresented: $folderEdit.presentation, presenting: folderEdit) { edit in
            TextField("Folder name", text: $folderName)
            Button(edit == .create ? "Create" : "Rename") { saveFolder(edit) }
                .disabled(YAWFServerLibrary.normalizedFolderName(folderName) == nil)
            Button("Cancel", role: .cancel) {}
        }
        .vpConfirmationReplay($deletingFolder)
        .alert("Delete this folder?", isPresented: $deletingFolder.presentation, presenting: deletingFolder) { folder in
            Button("Delete Folder", role: .destructive) { deleteFolder(folder) }
            Button("Cancel", role: .cancel) {}
        } message: { folder in
            Text("“\(folder.name)” will be removed. Its titles move to All Saved.")
        }
        .vpConfirmationReplay($removing)
        .alert("Remove from YAWF Library?", isPresented: $removing.presentation, presenting: removing) { entry in
            Button("Remove", role: .destructive) { remove(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("“\(entry.title)” will be removed from this folder on your YAWF server. Your on-device Library won’t change.")
        }
        .sheet(item: $openedTitle) { title in
            NavigationStack { DetailView(preview: title, onBack: { openedTitle = nil }) }
                .environment(appState)
        }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
            model.invalidate()
            selectedFolderID = nil
            revision &+= 1
        }
        .onDisappear { model.invalidate() }
    }

    private var subtitle: String {
        if let library = model.library { return "\(library.profileName)’s saved titles on your YAWF server." }
        return "Saved titles on your YAWF server, separate from this device’s Library."
    }

    private func selectedFolder(_ library: YAWFServerLibrary) -> YAWFServerLibrary.Folder? {
        selectedFolderID.flatMap(library.folder) ?? library.root
    }

    @ViewBuilder private func content(_ library: YAWFServerLibrary) -> some View {
        let folder = selectedFolder(library)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: VPSpace.tight) {
                ForEach(library.browsableFolders) { candidate in
                    let count = library.entries(in: candidate).count
                    Button {
                        selectedFolderID = candidate.id
                    } label: {
                        Text("\(library.displayName(of: candidate)) · \(count)")
                            .padding(.horizontal, VPSpace.normal)
                            .frame(minHeight: VPSpace.minTapTarget)
                    }
                    .buttonStyle(VPButtonStyle(kind: candidate.id == folder?.id ? .selected : .secondary))
                    .accessibilityAddTraits(candidate.id == folder?.id ? .isSelected : [])
                    .accessibilityLabel("\(library.displayName(of: candidate)), \(count) \(count == 1 ? "title" : "titles")")
                }
            }
        }
        if let folder, folder.canEdit {
            HStack {
                Button("Rename Folder", systemImage: "pencil") { folderName = folder.name; folderEdit = .rename(folder) }
                Button("Delete Folder…", systemImage: "trash", role: .destructive) { deletingFolder = folder }
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(model.isSaving)
        }
        if model.isSaving { ProgressView("Confirming the change…") }
        let entries = library.entries(in: folder)
        if entries.isEmpty {
            Text(folder?.isRoot != false
                 ? "Nothing saved yet. Open a title and choose YAWF Stream → Save to YAWF Library."
                 : "This folder is empty.")
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
            ForEach(entries) { entry in
                row(entry, library: library)
                Divider().overlay(VPColor.specularDim)
            }
        }
    }

    private func row(_ entry: YAWFServerLibrary.Entry, library: YAWFServerLibrary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(entry.media?.year.map { "\(entry.title) (\(String($0)))" } ?? entry.title)
                    .font(VPFont.rowTitle).foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text([entry.media?.type == .series ? "Series" : entry.media == nil ? nil : "Movie",
                      library.folder(entry.folderId).map { library.displayName(of: $0) }].compactMap { $0 }.joined(separator: " · "))
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            .accessibilityElement(children: .combine)
            // The same choices as the menu, for VoiceOver.
            .accessibilityActions {
                if !model.isSaving, entry.media != nil {
                    ForEach(library.browsableFolders.filter { $0.id != entry.folderId }) { target in
                        Button("Move to \(library.displayName(of: target))") { move(entry, to: target) }
                    }
                    Button("Remove from YAWF Library") { removing = entry }
                }
            }
            Spacer(minLength: 0)
            if let media = entry.media {
                Button("Open", systemImage: "chevron.forward") { openedTitle = media }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityLabel("Open \(entry.title)")
            }
            Menu {
                Section("Move to") {
                    ForEach(library.browsableFolders.filter { $0.id != entry.folderId }) { target in
                        Button(library.displayName(of: target)) { move(entry, to: target) }
                    }
                }
                Button("Remove…", systemImage: "trash", role: .destructive) { removing = entry }
            } label: {
                Label("Actions for \(entry.title)", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
            }
            .disabled(model.isSaving || entry.media == nil)
            .accessibilityIdentifier("yawf.library.entryActions")
        }
    }

    private var client: YAWFStreamClient { appState.yawfStreamClient }

    private func saveFolder(_ edit: FolderEdit) {
        let name = folderName
        folderEdit = nil
        let client = client
        Task {
            switch edit {
            case .create:
                await model.change(success: "Created “\(name.trimmingCharacters(in: .whitespacesAndNewlines))”.",
                    { try await client.createServerLibraryFolder(named: name, from: $0) },
                    reload: { try await client.serverLibrary() })
            case .rename(let folder):
                await model.change(success: "Renamed to “\(name.trimmingCharacters(in: .whitespacesAndNewlines))”.",
                    { try await client.renameServerLibraryFolder(folder, to: name, from: $0) },
                    reload: { try await client.serverLibrary() })
            }
        }
    }

    private func deleteFolder(_ folder: YAWFServerLibrary.Folder) {
        deletingFolder = nil
        let client = client
        Task {
            await model.change(success: "Deleted “\(folder.name)”.",
                { try await client.deleteServerLibraryFolder(folder, from: $0) },
                reload: { try await client.serverLibrary() })
            if selectedFolderID == folder.id { selectedFolderID = nil }
        }
    }

    private func move(_ entry: YAWFServerLibrary.Entry, to folder: YAWFServerLibrary.Folder) {
        let client = client
        let name = model.library?.displayName(of: folder) ?? folder.name
        Task {
            await model.change(success: "Moved “\(entry.title)” to \(name).",
                { try await client.moveServerLibraryEntry(entry, to: folder, from: $0) },
                reload: { try await client.serverLibrary() })
        }
    }

    private func remove(_ entry: YAWFServerLibrary.Entry) {
        removing = nil
        let client = client
        Task {
            await model.change(success: "Removed “\(entry.title)”.",
                { try await client.removeServerLibraryEntry(entry, from: $0) },
                reload: { try await client.serverLibrary() })
        }
    }
}

/// Title page → YAWF Stream → Save to YAWF Library.
struct DetailYAWFLibrarySheet: View {
    @Environment(AppState.self) private var appState
    let selected: MediaPreview
    @State private var model = YAWFServerLibraryModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    Text(selected.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    if let notice = model.notice { SettingsNoticeBanner(notice: notice) }
                    switch model.phase {
                    case .loading: ProgressView("Loading your YAWF Library…")
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.circle").foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    case .ready(let library):
                        Text("Choose a folder on \(library.profileName)’s YAWF Library. Your on-device Library won’t change.")
                            .foregroundStyle(VPColor.textSecondary).fixedSize(horizontal: false, vertical: true)
                        ForEach(library.browsableFolders) { folder in
                            let saved = isSaved(in: folder, library: library)
                            Button { save(to: folder) } label: {
                                Label(library.displayName(of: folder), systemImage: saved ? "checkmark.circle.fill" : "folder")
                                    .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                            }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .disabled(saved || model.isSaving)
                            .accessibilityValue(saved ? "Saved here" : "")
                        }
                        if model.isSaving { ProgressView("Saving…") }
                    }
                }
                .frame(maxWidth: 540)
                .padding(VPSpace.roomy)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("YAWF Library")
            .toolbar { ToolbarItem(placement: .confirmationAction) { VPDismissButton("Done").buttonStyle(VPBarButtonStyle(isText: true)) } }
            .task {
                let client = appState.yawfStreamClient
                await model.load { try await client.serverLibrary() }
            }
        }
    }

    /// Matches on the server's catalog ID when the title page's ID is that ID,
    /// or on the shared TMDB number otherwise.
    private func isSaved(in folder: YAWFServerLibrary.Folder, library: YAWFServerLibrary) -> Bool {
        library.entries(in: folder).contains { entry in
            entry.mediaId == selected.id
                || (entry.media?.type == selected.type && entry.media?.tmdbId != nil && entry.media?.tmdbId == selected.tmdbId)
        }
    }

    private func save(to folder: YAWFServerLibrary.Folder) {
        let client = appState.yawfStreamClient
        let selected = selected
        let name = model.library?.displayName(of: folder) ?? folder.name
        Task {
            await model.change(success: "Saved to \(name).",
                { try await client.saveToServerLibrary(selected, folder: folder, from: $0) },
                reload: { try await client.serverLibrary() })
        }
    }
}
