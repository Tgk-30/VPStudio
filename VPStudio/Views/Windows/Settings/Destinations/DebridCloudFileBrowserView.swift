import SwiftUI

struct DebridCloudFileBrowserView: View {
    let browser: DebridCloudFileBrowser
    @Environment(AppState.self) private var appState
    private var presentPlayerWindow = PlayerWindowPresentation()
    @State private var files: [DebridCloudVideoFile]?
    @State private var loadAttempt = UUID()
    @State private var isLoading = true
    @State private var feedback: String?
    @State private var openingID: Int?
    @State private var openTask: Task<Void, Never>?
    #if DEBUG && targetEnvironment(simulator)
    @State private var qaLeave: VPLeaveRequest?
    #endif

    var body: some View {
        VPPageShell(title: browser.transfer.title, subtitle: "Video files on \(browser.identity.account.service.displayName).",
                    suppressesBackgroundMaterial: true) {
            DebridCloudFileList(files: files, feedback: feedback, isLoading: isLoading, openingID: openingID,
                onReload: { loadAttempt = UUID() }, onPlay: open)
        }
        .navigationTitle("Cloud Video Files")
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .navigation) { backButton }
            #else
            ToolbarItem(placement: .topBarLeading) { backButton }
            #endif
        }
        #if !os(macOS)
        .navigationBarBackButtonHidden()
        .modifier(VPBackGesture(action: goBack))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .task(id: loadAttempt) { await loadFiles() }
        .onDisappear { openTask?.cancel() }
        #if DEBUG && targetEnvironment(simulator)
        .task { await exerciseCloudReturnForQA() }
        .background { VPLeavesPage(request: qaLeave) }
        #endif
    }

    private var backButton: some View {
        VPDismissButton(action: goBack) {
            Label(openingID == nil ? "Back to Transfers" : "Cancel Opening",
                  systemImage: openingID == nil ? "chevron.backward" : "xmark")
        }
            .buttonStyle(VPBarButtonStyle())
            .modifier(VPBackShortcut(action: goBack))
    }

    private func goBack(_ dismiss: DismissAction) {
        openTask?.cancel()
        dismiss()
    }

    private func loadFiles() async {
        guard !appState.isResettingAllData else { return }
        let attempt = loadAttempt
        let generation = appState.dataMutationGeneration
        isLoading = true
        feedback = nil
        files = nil
        defer { if loadAttempt == attempt { isLoading = false } }
        do {
            let result = try await appState.debridManager.cloudVideoFiles(for: browser)
            guard !Task.isCancelled, loadAttempt == attempt, generation == appState.dataMutationGeneration else { return }
            files = result
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, loadAttempt == attempt, generation == appState.dataMutationGeneration else { return }
            feedback = Self.message(for: error)
        }
    }

    private func open(_ file: DebridCloudVideoFile) {
        guard openingID == nil, !isLoading, files?.contains(file) == true, !appState.isResettingAllData else { return }
        guard appState.activePlayerSession == nil else {
            feedback = "Close the current video before opening this file."
            return
        }
        let generation = appState.dataMutationGeneration
        openingID = file.id
        feedback = nil
        openTask = Task { @MainActor in
            defer { openingID = nil; openTask = nil }
            @MainActor func ownsLaunch() -> Bool {
                !Task.isCancelled && openingID == file.id && generation == appState.dataMutationGeneration
                    && !appState.isResettingAllData && appState.activePlayerSession == nil
            }
            do {
                let request = try await appState.debridManager.cloudPlaybackRequest(for: file, in: browser)
                guard ownsLaunch(), request.playbackScope.admits(request.stream) else { return }
                let admission = await appState.confirmEmbeddedPlayback(request.stream, ownsLaunch: ownsLaunch)
                guard ownsLaunch(), admission != .superseded else { return }
                guard admission == .allowed else {
                    feedback = admission.message
                    return
                }
                _ = try await appState.debridManager.confirmCloudFileBrowser(browser)
                guard ownsLaunch() else { return }
                appState.beginEmbeddedPlayerSession(request)
                presentPlayerWindow(request)
            } catch is CancellationError {
                return
            } catch {
                guard ownsLaunch() else { return }
                switch error {
                case DebridCloudTransferError.disconnected, DebridCloudTransferError.changedAccount,
                     DebridError.unauthorized, DebridError.httpError(403, _):
                    files = nil
                default: break
                }
                feedback = Self.message(for: error)
            }
        }
    }

    private static func message(for error: Error) -> String {
        switch error {
        case DebridCloudTransferError.changedAccount, DebridCloudTransferError.disconnected:
            return "The saved account changed. Go back and reopen the transfer."
        case DebridError.unauthorized, DebridError.httpError(403, _):
            return "The provider didn't allow access. Check the saved account in Settings."
        case DebridCloudTransferError.fileUnavailable, DebridError.fileNotReady:
            return "This file is no longer confirmed ready. Refresh the transfer to check again."
        default:
            return "The cloud file couldn’t be checked. No new transfer was started."
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseCloudReturnForQA() async {
        guard FunctionalSimulatorQA.claimCloudPlaybackReturn("files") else { return }
        do {
            for _ in 0..<80 where files == nil { try await Task.sleep(for: .milliseconds(200)) }
            guard let files, files.map(\.id) == [41, 73] else { return }
            for file in files {
                try await Task.sleep(for: .seconds(6))
                open(file)
                for _ in 0..<80 where appState.activePlayerSession == nil {
                    try await Task.sleep(for: .milliseconds(200))
                }
                guard let session = appState.activePlayerSession, session.mediaTitle == file.name else { return }
                for _ in 0..<240 {
                    if appState.activePlayerSession == nil, !appState.isPlayerSessionClosing(nil) { break }
                    try await Task.sleep(for: .milliseconds(200))
                }
                guard appState.activePlayerSession == nil else { return }
                PlaybackTrace.emit("QA cloud returned to files id=\(file.id)")
            }
            try await Task.sleep(for: .seconds(6))
            openTask?.cancel()
            qaLeave = VPLeaveRequest(after: { PlaybackTrace.emit("QA cloud Back to transfers") })
        } catch { return }
    }
    #endif
}

struct DebridCloudFileList: View {
    let files: [DebridCloudVideoFile]?
    let feedback: String?
    let isLoading: Bool
    let openingID: Int?
    let onReload: () -> Void
    let onPlay: (DebridCloudVideoFile) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VPSettingsSection(title: "Video Files", systemImage: "film") {
            if let feedback { SettingsNoticeBanner(notice: .warning(feedback)) }
            if isLoading {
                InlineLoadingStatusView(title: "Checking finished files…")
            } else if let files, !files.isEmpty {
                Text("Cloud files play from the beginning and don’t change your viewing history.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                    ForEach(files) { file in
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                            : AnyLayout(HStackLayout(spacing: VPSpace.normal))
                        layout {
                            fileLabel(file)
                            Button(openingID == file.id ? "Opening…" : "Play", systemImage: "play.fill") {
                                onPlay(file)
                            }
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .disabled(openingID != nil)
                            .accessibilityLabel("Play \(file.name)")
                            .accessibilityIdentifier("debrid.cloud.play.\(file.id)")
                        }
                        .padding(.vertical, VPSpace.tight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .vpSettingsRowDivider()
                    }
                }
            } else if files != nil {
                ContentUnavailableView("No Ready Video Files", systemImage: "film.slash",
                    description: Text("This transfer has no video files that can be opened individually."))
            }
            if !isLoading {
                Button("Refresh Files", systemImage: "arrow.clockwise", action: onReload)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(openingID != nil)
            }
        }
    }

    private func fileLabel(_ file: DebridCloudVideoFile) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(file.name)
                .font(VPFont.rowTitle)
                .foregroundStyle(VPColor.textPrimary)
            let byteLabel = file.reference.sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            let details = [file.folder, byteLabel].compactMap { $0 }.joined(separator: " · ")
            if !details.isEmpty {
                Text(details)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
