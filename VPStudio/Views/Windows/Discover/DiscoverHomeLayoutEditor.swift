import SwiftUI

struct DiscoverHomeLayoutRequest: Identifiable {
    let id = UUID()
    let snapshot: DiscoverHomeLayoutStore.Snapshot
}

struct DiscoverHomeLayoutEditor: View {
    let request: DiscoverHomeLayoutRequest
    let semantics: MetadataDiscoverySemantics
    let apply: (DiscoverHomeLayout, Bool) -> Bool
    @State private var draft: DiscoverHomeLayout
    @State private var restoresUnreadableLayout = false
    @State private var errorMessage: String?

    init(request: DiscoverHomeLayoutRequest, semantics: MetadataDiscoverySemantics,
         apply: @escaping (DiscoverHomeLayout, Bool) -> Bool) {
        self.request = request
        self.semantics = semantics
        self.apply = apply
        _draft = State(initialValue: request.snapshot.layout)
    }

    private var canEdit: Bool { request.snapshot.canEdit || restoresUnreadableLayout }
    private var canApply: Bool { canEdit && (restoresUnreadableLayout || draft != request.snapshot.layout) }

    var body: some View {
        NavigationStack {
            DiscoverHomeLayoutForm(draft: $draft, semantics: semantics, canEdit: canEdit, errorMessage: errorMessage) {
                draft = .init()
                restoresUnreadableLayout = !request.snapshot.canEdit
            }
            .navigationTitle("Customize Home")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Cancel").buttonStyle(VPBarButtonStyle(isText: true))
                }
                ToolbarItem(placement: .confirmationAction) {
                    VPDismissButton("Apply") { dismiss in
                        if apply(draft, restoresUnreadableLayout) { dismiss() }
                        else { errorMessage = "Your saved layout changed. Close this editor and reopen it to try again." }
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(!canApply)
                    .accessibilityIdentifier("discover.layout.apply")
                }
            }
        }
    }
}

struct DiscoverHomeLayoutForm: View {
    @Binding var draft: DiscoverHomeLayout
    let semantics: MetadataDiscoverySemantics
    let canEdit: Bool
    let errorMessage: String?
    let restoreDefaults: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Form {
            Section {
                Text("Show the shelves you use and put them in the order you want. This does not change your library or history.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Watchlist and Favorites show titles saved on this device. They aren’t shown when Home uses a YAWF server catalog.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !canEdit {
                    Label("This version can’t read your saved layout. Restore Defaults and Apply to replace it.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(VPColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(VPColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    draft.putContinueWatchingFirst()
                } label: {
                    Label("Put Continue Watching First", systemImage: "play.circle")
                }
                .disabled(!canEdit)
                .accessibilityIdentifier("discover.layout.resumeFirst")
                Button("Restore Defaults", action: restoreDefaults)
                    .accessibilityIdentifier("discover.layout.restore")
            }
            Section {
                ForEach(draft.order, id: \.self) { section in
                    shelfRow(section)
                }
            } header: {
                Text("Shelf order · \(draft.shownCount) enabled")
            } footer: {
                Text(draft.shownCount == 1
                    ? "Keep at least one shelf enabled. Some shelves need saved titles or a connected provider."
                    : "Use the arrows to move shelves up or down. Some shelves need saved titles or a connected provider.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!canEdit)
        }
        .formStyle(.grouped)
    }

    private func shelfRow(_ section: DiscoverHomeSection) -> some View {
        let title = section.layoutLabel(semantics: semantics)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    visibilityToggle(for: section, title: title)
                    moveControls(for: section, title: title)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        visibilityToggle(for: section, title: title)
                        moveControls(for: section, title: title)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        visibilityToggle(for: section, title: title)
                        moveControls(for: section, title: title)
                    }
                }
            }
        }
        .frame(minHeight: VPSpace.minTapTarget)
        .accessibilityIdentifier("discover.layout.shelf.\(section.layoutID ?? "")")
    }

    private func visibilityToggle(for section: DiscoverHomeSection, title: String) -> some View {
        Toggle(isOn: Binding(get: { draft.isShown(section) }, set: { draft.setShown($0, for: section) })) {
            Label(title, systemImage: section.layoutSymbol)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(draft.shownCount == 1 && draft.isShown(section))
    }

    private func moveControls(for section: DiscoverHomeSection, title: String) -> some View {
        HStack(spacing: 5) {
            moveButton(for: section, title: title, step: -1)
            moveButton(for: section, title: title, step: 1)
        }
    }

    private func moveButton(for section: DiscoverHomeSection, title: String, step: Int) -> some View {
        Button {
            draft.move(section, by: step)
        } label: {
            Image(systemName: step < 0 ? "arrow.up" : "arrow.down")
                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.borderless)
        .disabled(!draft.canMove(section, by: step))
        .accessibilityLabel("Move \(title) \(step < 0 ? "up" : "down")")
    }
}

struct DiscoverHomeColumn<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVStack(alignment: .leading, spacing: DiscoverLayoutPolicy.homeColumnSpacing, content: content)
            .scrollTargetLayout()
    }
}

struct DiscoverHomeShelfStack<Content: View>: View {
    let sections: [DiscoverHomeSection]
    @ViewBuilder let content: (DiscoverHomeSection) -> Content

    var body: some View {
        ForEach(sections, id: \.self) { section in
            content(section)
                .limitArtworkDemandToScrollViewport()
                .id(section)
        }
    }
}
