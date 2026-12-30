import SwiftUI

struct CompletedDownloadsReviewSheet: View {
    let review: CompletedDownloadsReview
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                CompletedDownloadsReviewContent(review: review)
                    .padding(VPSpace.roomy)
            }
            Divider()
            CompletedDownloadsReviewActions(review: review, cancel: cancel, confirm: confirm)
                .padding(VPSpace.normal)
        }
        .frame(minWidth: 440, idealWidth: 620, maxWidth: 760, minHeight: 420, idealHeight: 560)
        .presentationSizing(.fitted)
    }
}

struct CompletedDownloadsReviewContent: View {
    let review: CompletedDownloadsReview

    var body: some View {
        LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("Review Completed Downloads")
                    .font(VPFont.title2)
                    .accessibilityAddTraits(.isHeader)
                Text("Only the downloads listed here will be removed. Downloads that finish during this review are kept.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                Text("This can’t be undone.")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(VPColor.warning)
            }
            .fixedSize(horizontal: false, vertical: true)

            ForEach(review.items) { item in
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(item.title).font(.headline)
                    if !item.detail.isEmpty { Text(item.detail).font(.callout) }
                    if item.fileName != item.title && item.fileName != item.detail {
                        Text(item.fileName).font(.caption).foregroundStyle(VPColor.textSecondary)
                    }
                    if !item.hasFile {
                        Text("File unavailable on this device")
                            .font(.caption).foregroundStyle(VPColor.textSecondary)
                    } else if let bytes = item.bytes, bytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            .font(.caption).foregroundStyle(VPColor.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(VPSpace.snug)
                .glassSurface(.rest)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CompletedDownloadsReviewActions: View {
    let review: CompletedDownloadsReview
    let cancel: () -> Void
    let confirm: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: VPSpace.tight) { actions }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.snug) { actions }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: VPSpace.tight) { actions }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Cancel", role: .cancel, action: cancel)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("downloads.clearReview.cancel")
        Button(review.deleteTitle, role: .destructive, action: confirm)
            .buttonStyle(VPButtonStyle(kind: .destructive))
            .accessibilityIdentifier("downloads.clearReview.confirm")
    }
}
