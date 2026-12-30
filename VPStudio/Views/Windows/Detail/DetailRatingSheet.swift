import SwiftUI

struct DetailRatingSheet: View {
    let viewModel: DetailViewModel
    @Binding var isShowing: Bool

    @State private var draft: DetailRatingDraft?
    @State private var readError: String?
    @State private var writeError: String?
    @State private var requiresReload = false
    @State private var reloadID = 0
    @State private var saveTask: Task<Void, Never>?
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Group {
                if let current = draft {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            DetailRatingEditor(draft: Binding(get: { draft ?? current }, set: { draft = $0 }))
                                .disabled(isSaving)
                            if let writeError {
                                Label(writeError, systemImage: "exclamationmark.circle")
                                    .foregroundStyle(VPColor.textSecondary)
                                if requiresReload { Button("Reload Rating") { reloadID += 1 } }
                            }
                        }
                        .padding(24)
                    }
                } else if let readError {
                    ContentUnavailableView {
                        Label("Rating unavailable", systemImage: "star.slash")
                    } description: {
                        Text(readError)
                    } actions: {
                        Button("Retry") { reloadID += 1 }
                    }
                } else {
                    ProgressView("Loading saved rating…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Rate Title")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isShowing = false }.buttonStyle(VPBarButtonStyle(isText: true)).disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save", action: save).buttonStyle(VPBarButtonStyle(isText: true))
                        .disabled(draft?.change == nil || isSaving || requiresReload)
                        .accessibilityIdentifier("detail.rating.save")
                }
            }
        }
        .frame(minWidth: 430, idealWidth: 560, minHeight: 360, idealHeight: 520)
        .interactiveDismissDisabled(isSaving)
        .task(id: reloadID) { await load() }
        .onDisappear { saveTask?.cancel(); saveTask = nil }
    }

    private func load() async {
        draft = nil
        readError = nil
        writeError = nil
        requiresReload = false
        do {
            let value = try await viewModel.readRatingDraft()
            try Task.checkCancellation()
            draft = value
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            readError = (error as? DetailRatingEditError)?.errorDescription
                ?? "Couldn’t read the saved rating. Try again."
        }
    }

    private func save() {
        guard let draft, draft.change != nil, !isSaving, !requiresReload else { return }
        writeError = nil
        isSaving = true
        saveTask = Task { @MainActor in
            defer { isSaving = false; saveTask = nil }
            do {
                try await viewModel.commitRatingDraft(draft)
                guard !Task.isCancelled else { return }
                isShowing = false
            } catch is CancellationError {
                return
            } catch let error as TasteRatingWriteError {
                guard !Task.isCancelled else { return }
                requiresReload = true
                writeError = error.errorDescription
            } catch {
                guard !Task.isCancelled else { return }
                writeError = (error as? DetailRatingEditError)?.errorDescription
                    ?? "Couldn’t save your rating. Your draft is still here."
            }
        }
    }
}

struct DetailRatingEditor: View {
    @Binding var draft: DetailRatingDraft
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(draft.target.title)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(status)
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
            if draft.change == .remove {
                Button {
                    draft.restoreSavedValue()
                } label: {
                    Text("Keep Saved Rating").frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(.bordered)
            } else if draft.scale == .likeDislike {
                let layout = size.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    option(1, label: "Like", icon: "hand.thumbsup")
                    option(0, label: "Dislike", icon: "hand.thumbsdown")
                }
            } else if draft.scale == .oneToTen {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: size.isAccessibilitySize ? 2 : 5),
                          spacing: 8) {
                    ForEach(1...10, id: \.self) { value in
                        option(Double(value), label: "\(value)", accessibilityLabel: "\(value) out of 10")
                    }
                }
            } else {
                hundredPointControl
            }
            if draft.savedEventID != nil && draft.change != .remove {
                Button(role: .destructive) {
                    draft.remove()
                } label: {
                    Label("Remove Rating", systemImage: "xmark.circle")
                        .frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Removes the rating when you save.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var status: String {
        if draft.change == .remove { return "Rating will be removed when you save." }
        if let value = draft.value {
            let prefix = draft.change == nil ? "Saved" : "Draft"
            return "\(prefix): \(draft.scale.format(value))"
        }
        return "Not rated yet"
    }

    private var hundredPointControl: some View {
        VStack(alignment: .leading, spacing: 12) {
            Slider(value: Binding(get: { draft.sliderValue }, set: { draft.choose($0) }),
                   in: draft.scale.minimumValue...draft.scale.maximumValue, step: 1) {
                Text("Rating out of 100")
            }
            .labelsHidden()
            .accessibilityLabel("Rating out of 100")
            .accessibilityValue("\(Int(draft.sliderValue)) out of 100")
            HStack {
                Text("0")
                Spacer()
                Text("100")
            }
            .font(.caption)
            .foregroundStyle(VPColor.textSecondary)
            HStack(spacing: 12) {
                adjustment(-1, label: "Decrease rating", icon: "minus")
                Text("\(Int(draft.sliderValue)) / 100").monospacedDigit()
                adjustment(1, label: "Increase rating", icon: "plus")
            }
            if draft.value == nil {
                Button { draft.choose(50) } label: {
                    Text("Choose 50").frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func adjustment(_ delta: Double, label: String, icon: String) -> some View {
        let target = draft.sliderValue + delta
        return Button { draft.choose(target) } label: {
            Label(label, systemImage: icon).labelStyle(.iconOnly)
        }
        .buttonStyle(VPButtonStyle(kind: .icon))
        .accessibilityLabel(label)
        .disabled(!(draft.scale.minimumValue...draft.scale.maximumValue).contains(target))
    }

    private func option(_ value: Double, label: String, icon: String? = nil, accessibilityLabel: String? = nil) -> some View {
        let selected = draft.value == value
        return Button { draft.choose(value) } label: {
            Group {
                if let icon { Label(label, systemImage: icon) } else { Text(label).monospacedDigit() }
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: selected ? .primary : .secondary))
        .accessibilityLabel(accessibilityLabel ?? label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
