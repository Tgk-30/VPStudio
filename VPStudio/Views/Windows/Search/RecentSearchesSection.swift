import SwiftUI

struct RecentSearchesSection: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showsAll = false
    @VPConfirmation private var confirmsClear = false
    let searches: [String]
    var access: RecentSearchHistoryAccess = .available
    var saveFailed = false
    let onSelect: (String) -> Void
    let onRemove: (String) -> Void
    let onClear: () -> Void
    var onRetry: () -> Void = {}

    private var previewCount: Int { textSize.isAccessibilitySize ? 2 : 4 }
    private var columns: [GridItem] {
        textSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 296), spacing: VPSpace.snug)]
    }

    var body: some View {
        Group {
            switch access {
            case .checking:
                EmptyView()
            case .guest:
                notice("Guest Mode", message: "Recent searches are hidden. New searches won’t be added to the list.",
                       symbol: "person.crop.circle.badge.checkmark")
            case .unavailable:
                notice("Recent searches unavailable", message: "Search still works. Try again to load the saved list.",
                       symbol: "exclamationmark.circle", offersRetry: true)
            case .available:
                if !searches.isEmpty || saveFailed { recentContent }
            }
        }
        .vpConfirmationReplay($confirmsClear, dialog: true)
        .confirmationDialog("Clear recent searches?", isPresented: $confirmsClear.presentation, titleVisibility: .visible) {
            Button("Clear Recent Searches", role: .destructive) {
                guard access == .available else { return }
                onClear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the recent search list on this device. Your library and watch history stay unchanged.")
        }
        .onChange(of: access) { _, value in
            if value != .available {
                confirmsClear = false
                showsAll = false
            }
        }
    }

    private var recentContent: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.roomy) {
                    heading.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    clearButton.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    heading
                    clearButton
                }
            }
            if saveFailed {
                notice("Changes not saved", message: "Your changes are still here. Try again to save them on this device.",
                       symbol: "exclamationmark.circle", offersRetry: true)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: VPSpace.snug) {
                ForEach(Array(searches.prefix(showsAll ? searches.count : previewCount)), id: \.self) { term in
                    RecentSearchRow(term: term, onSelect: { onSelect(term) }, onRemove: { onRemove(term) })
                }
            }
            if searches.count > previewCount {
                Button(showsAll ? "Show fewer searches" : "Show all \(searches.count) searches",
                       systemImage: showsAll ? "chevron.up" : "chevron.down") { showsAll.toggle() }
                    .buttonStyle(VPButtonStyle(kind: .tertiary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label("Recent searches", systemImage: "clock")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Pick up a search where you left off.")
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var clearButton: some View {
        if !searches.isEmpty {
            Button("Clear All") { confirmsClear = true }
                .buttonStyle(VPButtonStyle(kind: .tertiary))
                .accessibilityLabel("Clear recent searches")
                .accessibilityHint("Opens a confirmation before removing the saved list.")
                .accessibilityIdentifier("search.recent.clear")
        }
    }

    private func notice(_ title: String, message: String, symbol: String, offersRetry: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if offersRetry {
                Button("Try Again", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(VPSpace.normal)
        .glassSurface(.rest, cornerRadius: VPRadius.control)
    }
}

private struct RecentSearchRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let term: String
    let onSelect: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: VPSpace.tight) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(term)
                        .font(.headline)
                        .foregroundStyle(VPColor.textPrimary)
                        .lineLimit(textSize.isAccessibilitySize ? 3 : 2)
                    Text("Search again")
                        .font(.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
                .padding(.leading, VPSpace.normal)
                .padding(.vertical, VPSpace.tight)
                .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .vpInteractive()
            .accessibilityLabel("Search for \(term) again")

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .vpInteractive()
            .accessibilityLabel("Remove \(term) from recent searches")
        }
        .glassSurface(.rest, cornerRadius: VPRadius.control)
    }
}
