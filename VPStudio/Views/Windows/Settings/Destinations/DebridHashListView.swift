import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct DebridHashListView: View {
    let model: DebridHashListModel
    let accountLabel: String?
    @Environment(AppState.self) private var appState
    @State private var work: Task<Void, Never>?
    @State private var assistants: [AIAssistantManager.ListAssistant] = []
    @State private var assistant: AIAssistantManager.ListAssistant?
    @State private var prompt = ""
    @State private var count = 8
    @State private var accessError: String?
    @State private var ready = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    Label(accountName, systemImage: "cloud.fill")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    if let message = accessError ?? model.notice {
                        SettingsNoticeBanner(notice: .warning(message))
                    }
                    if ready {
                        switch model.page {
                        case .start: start
                        case .assistant: generator
                        case .share, .review, .results:
                            DebridListReview(model: model, onCopy: copy, onConfirm: confirm)
                        }
                    } else if accessError == nil {
                        ProgressView("Checking account…")
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(model.approval?.id ?? model.scope.id)
            .id(model.page)
            .navigationTitle(title)
            .toolbar {
                if model.page != .start, !model.busy, !model.scope.selectedOnly {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back", systemImage: "chevron.backward") {
                            if model.approval != nil { model.cancelApproval() } else { model.back() }
                        }.buttonStyle(VPBarButtonStyle())
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    VPDismissButton(model.page == .results && !model.busy ? "Done" : "Close").buttonStyle(VPBarButtonStyle(isText: true))
                        .disabled(model.busy && model.page == .results)
                }
            }
        }
        .frame(idealWidth: 580, idealHeight: 560)
        .interactiveDismissDisabled(model.busy && model.page == .results)
        .task {
            do {
                let saved = try await connection()
                guard saved.identity == model.scope.identity else { throw DebridHashList.Failure.changed }
                assistants = await appState.aiAssistantManager.listAssistants()
                try Task.checkCancellation()
                assistant = assistants.count == 1 ? assistants.first : nil
                ready = true
            } catch {
                accessError = "Check the saved account and leave Guest Mode before using hash lists."
            }
        }
        .onDisappear {
            model.invalidate()
            work?.cancel()
        }
    }

    private var accountName: String {
        let provider = model.scope.identity.account.service.displayName
        return accountLabel.map { "\(provider) · \($0)" } ?? provider
    }

    private var title: String {
        switch model.page {
        case .start: "Transfer Lists"
        case .assistant: "Make a List"
        case .review: model.approval == nil ? "Review Transfers" : "Confirm Import"
        case .share: "Share Transfers"
        case .results: model.busy ? "Adding Transfers" : "Import Results"
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Text("Bring a list from YAWF Stream")
                .font(.title3.bold())
            Text("Paste a shared hash list or one 40-character hash per line. You’ll choose what to add before anything is sent.")
                .foregroundStyle(.secondary)
            PasteButton(payloadType: String.self) { values in
                guard let value = values.first else { return }
                startWork { await model.paste(value) }
            }
            .accessibilityLabel("Paste and preview a hash list")
            .frame(minHeight: VPSpace.minTapTarget)
            if model.busy { ProgressView("Reading list…") }
            Divider()
            if !model.export.entries.isEmpty {
                Button("Share Transfers", systemImage: "square.and.arrow.up", action: model.showExport)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
            Text(DebridListReview.scopeDescription(model))
                .font(.callout).foregroundStyle(.secondary)
            if !assistants.isEmpty {
                Divider()
                Button("Make a List with AI", systemImage: "sparkles", action: model.showAssistant)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
        }
        .disabled(model.busy)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var generator: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Picker("Assistant", selection: $assistant) {
                if assistants.count > 1 {
                    Text("Choose an assistant").tag(AIAssistantManager.ListAssistant?.none)
                }
                ForEach(assistants) { item in
                    Text("\(item.kind.displayName) · \(item.model)").tag(Optional(item))
                }
            }
            TextField("Describe the films or series you want", text: $prompt, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...4)
            Stepper("Up to \(count) titles", value: $count, in: 1...20)
            Text("Only your prompt goes to the assistant. Your indexers look up suggested titles and the cloud checks availability. This won’t add transfers.")
                .foregroundStyle(.secondary).font(.callout)
            if prompt.utf8.count > 2048 { Text("Shorten the request to continue.").foregroundStyle(VPColor.warning) }
            if model.busy {
                ProgressView("Finding transfers…")
            } else {
                Button("Find Transfers", systemImage: "magnifyingglass", action: generate)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .disabled(assistant == nil || prompt.utf8.count > 2048 || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .disabled(model.busy)
    }

    private func connection() async throws -> DebridCloudTransferConnection {
        guard model.isValid, !appState.isResettingAllData,
              try await !appState.settingsManager.getBool(key: SettingsKeys.guestModeEnabled) else {
            throw DebridHashList.Failure.changed
        }
        let result = try await appState.debridManager.cloudTransferConnection(for: model.scope.identity.account)
        guard model.isValid, !appState.isResettingAllData else { throw DebridHashList.Failure.changed }
        return result
    }

    private func startWork(_ action: @escaping @MainActor () async -> Void) {
        guard model.isValid, work == nil else { return }
        work = Task { @MainActor in
            if !Task.isCancelled { await action() }
            work = nil
        }
    }

    private func generate() {
        guard let assistant else { return }
        startWork {
            let indexers = appState.indexerManager
            await model.generate(prompt: prompt, count: count, recommend: { text, limit in
                try await indexers.ensureInitialized()
                guard await !indexers.configuredIndexerNames().isEmpty else { throw DebridHashList.Failure.noIndexers }
                return try await appState.aiAssistantManager.recommendForList(text, count: limit, using: assistant)
            }, search: { try await indexers.searchByQuery(query: $0, type: $1) }, connection: connection)
        }
    }

    private func copy() {
        startWork {
            await model.copy(connection: connection) { text in
                #if canImport(UIKit)
                UIPasteboard.general.string = text
                #elseif canImport(AppKit)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                #endif
            }
        }
    }

    private func confirm(_ approval: DebridHashListModel.Approval) {
        startWork { await model.submit(approval, connection: connection) }
    }
}

struct DebridListReview: View {
    @Bindable var model: DebridHashListModel
    let onCopy: () -> Void
    let onConfirm: (DebridHashListModel.Approval) -> Void

    static func scopeDescription(_ model: DebridHashListModel) -> String {
        let count = model.export.entries.count
        let scope = model.scope.isRefined ? "matching" : "loaded"
        let detail = count == 0 ? "No \(scope) transfers with shareable hashes."
            : "\(count) unique \(scope) \(count == 1 ? "transfer" : "transfers") available to share."
        return model.scope.hasMore ? detail + " Load more on the previous screen to include another page." : detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            header
            if !model.unresolved.isEmpty {
                DisclosureGroup("Not found (\(model.unresolved.count))") {
                    ForEach(model.unresolved.indices, id: \.self) { index in Text(verbatim: model.unresolved[index]) }
                }
            }
            LazyVStack(alignment: .leading, spacing: VPSpace.tight) {
                ForEach(model.approval?.entries ?? model.entries) { entry in
                    row(entry)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder var header: some View {
        if model.page == .results {
            Text("\(model.addedCount) of \(model.entries.count) added").font(.title2.bold())
            if model.busy {
                ProgressView(value: Double(model.outcomes.count), total: Double(model.entries.count))
                Button(model.isStopping ? "Stopping…" : "Stop Adding", action: model.stopAfterCurrent)
                    .buttonStyle(VPButtonStyle(kind: .secondary)).disabled(model.isStopping)
                Text("Any request already sent will finish.").foregroundStyle(.secondary)
            } else {
                Text("Added transfers can take time to appear. Your provider may still need a file selection.")
                    .foregroundStyle(.secondary)
            }
        } else if let approval = model.approval {
            Text("Add \(approval.entries.count) to \(model.scope.identity.account.service.displayName)?")
                .font(.title2.bold())
            Text("Only add transfers you trust. They may use cloud storage or bandwidth. No files will be downloaded to this device.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Confirm Add", systemImage: "plus.icloud") { onConfirm(approval) }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityIdentifier("debrid.cloud.confirmImport")
        } else {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                if model.page == .share {
                    Toggle("Include names", isOn: $model.includeNames)
                        .frame(minHeight: VPSpace.minTapTarget)
                    Text("Anyone with the list can identify the transfers from their hashes.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                if model.omitted > 0 {
                    Text(model.page == .share ? "\(model.omitted) duplicates or unsupported hashes omitted."
                        : "\(model.omitted) already loaded, repeated or invalid entries skipped.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.tight) { actions }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: VPSpace.tight) { actions }
                }
                if model.copied { Label("Copied for YAWF Stream", systemImage: "checkmark.circle.fill") }
            }
            .disabled(model.busy)
        }
    }

    @ViewBuilder private var actions: some View {
        let count = model.selection.count
        if model.page == .share {
            Button("Copy List (\(count))", systemImage: "doc.on.doc", action: onCopy)
                .buttonStyle(VPButtonStyle(kind: .primary)).disabled(count == 0)
        } else {
            Button("Review \(count)", systemImage: "checklist", action: model.prepareApproval)
                .buttonStyle(VPButtonStyle(kind: .primary)).disabled(count == 0)
        }
        Button(count == model.entries.count ? "Clear All" : "Select All", action: model.toggleAll)
            .buttonStyle(VPButtonStyle(kind: .secondary))
    }

    @ViewBuilder func row(_ entry: DebridHashList.Entry) -> some View {
        let selectable = model.approval == nil && model.page != .results
        let selected = model.selection.contains(entry.id)
        let details = VStack(alignment: .leading, spacing: VPSpace.micro) {
            if let name = entry.name {
                Text(verbatim: name).font(.headline)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Give hashes natural breaks. At large text sizes SwiftUI can
            // otherwise insert hyphens that aren't part of the identifier.
            let groups = stride(from: 0, to: entry.id.count, by: 8).map { String(entry.id.dropFirst($0).prefix(8)) }
            Text(verbatim: groups.joined(separator: " ")).font(.caption.monospaced()).foregroundStyle(.secondary)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityLabel(Text(verbatim: entry.id))
                .fixedSize(horizontal: false, vertical: true)
            if model.page == .results {
                let label = model.current == entry.id ? "Adding…" : (model.busy ? "Waiting" : "Not sent")
                Text(model.outcomes[entry.id]?.rawValue ?? label).font(.subheadline.bold())
                    .foregroundStyle(model.outcomes[entry.id] == .added ? VPColor.success : VPColor.textPrimary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if selectable {
                Button { model.toggle(entry) } label: {
                    HStack(spacing: VPSpace.normal) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(selected ? VPColor.accentLight : VPColor.textSecondary)
                            .accessibilityHidden(true)
                        details
                    }
                    .frame(minHeight: VPSpace.minTapTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(model.busy)
            } else {
                details.accessibilityElement(children: .combine)
            }
        }
        .padding(VPSpace.normal)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: VPRadius.control))
    }
}
