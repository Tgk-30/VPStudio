import SwiftUI

struct DownloadTransferPresentation {
    enum Action: CaseIterable {
        case play, checkFile, pause, resume, retry, cancel, delete

        var title: String {
            switch self {
            case .play: "Play file"
            case .checkFile: "Check File"
            case .pause: "Pause"
            case .resume: "Resume transfer"
            case .retry: "Retry transfer"
            case .cancel: "Cancel transfer"
            case .delete: "Delete"
            }
        }

        var accessibilityTitle: String {
            switch self {
            case .pause: "Pause transfer"
            case .delete: "Delete download"
            default: title
            }
        }

        var icon: String {
            switch self {
            case .play: "play.fill"
            case .checkFile: "arrow.clockwise"
            case .pause: "pause.fill"
            case .resume: "arrow.forward"
            case .retry: "arrow.clockwise"
            case .cancel: "xmark"
            case .delete: "trash"
            }
        }
    }

    let task: DownloadTask
    let groupTitle: String

    var individualTitle: String? {
        let title = task.displayTitle
        return title == groupTitle || title == task.fileName ? nil : title
    }

    var primaryAction: Action? {
        switch task.status {
        case .resolving, .queued, .downloading: .pause
        case .paused: .resume
        case .cancelled: .retry
        // Retry only where it can help; otherwise Delete stays (secondary).
        case .failed: retryHelps ? .retry : nil
        case .completed: fileUnavailable ? .checkFile : .play
        }
    }

    var fileUnavailable: Bool { DownloadWatchCatalog.isUnavailable(task) }
    var retryHelps: Bool { DownloadRetryPolicy.outcome(forStoredMessage: task.errorMessage) == .retryHelps }
    /// Said under the reason when Retry isn't offered.
    var cannotRetryNote: String? { task.status == .failed && !retryHelps ? DownloadRetryPolicy.cannotRetryNote : nil }
    var statusTitle: String { fileUnavailable ? "File unavailable" : task.status.rawValue.capitalized }
    var secondaryActions: [Action] { task.status.canCancel ? [.cancel, .delete] : [.delete] }
    var showsTransferProgress: Bool { task.status.canCancel }

    var progress: Double {
        DownloadProgressPolicy.normalizedProgress(
            progress: task.progress, bytesWritten: task.bytesWritten,
            totalBytes: task.totalBytes, status: task.status
        )
    }

    func isEnabled(_ action: Action, pending: Bool, preparingPlayback: Bool) -> Bool {
        !pending && (action == primaryAction || secondaryActions.contains(action))
            && (action != .play || !preparingPlayback)
    }
}

/// Both queue appearances share the same hierarchy and action meanings.
struct DownloadTransferRow: View {
    let presentation: DownloadTransferPresentation
    let progressLabel: String
    let sizeLabel: String?
    let statusTint: Color
    let progressTint: Color
    let pending: Bool
    let preparingPlayback: Bool
    let perform: (DownloadTransferPresentation.Action) -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group {
            if textSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: VPSpace.snug) {
                        summary.frame(minWidth: 230, alignment: .leading)
                        Spacer(minLength: 0)
                        HStack(spacing: VPSpace.tight) { actions }
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    stacked
                }
            }
        }
        .padding(.horizontal, VPSpace.snug)
        .padding(.vertical, DownloadsLayoutPolicy.taskRowVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            summary
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) { actions }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            if let title = presentation.individualTitle {
                Text(title)
                    .font(VPFont.bodyEmphasis)
                    .foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(presentation.task.fileName)
                .font(presentation.individualTitle == nil ? VPFont.bodyEmphasis : VPFont.caption)
                .foregroundStyle(presentation.individualTitle == nil ? VPColor.textPrimary : VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                VPBadge(text: presentation.statusTitle,
                        tint: presentation.fileUnavailable ? VPColor.warning : statusTint)
                if let sizeLabel {
                    Text(sizeLabel)
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }

            if presentation.showsTransferProgress {
                VPProgressBar(value: presentation.progress, height: 6, label: progressLabel, tint: progressTint)
                    .padding(.top, VPSpace.micro)
            }
            if presentation.fileUnavailable {
                Text("Checks the existing file without starting a download.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = presentation.task.errorMessage, !message.isEmpty {
                Text(message)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = presentation.cannotRetryNote {
                Text(note)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let action = presentation.primaryAction {
            actionButton(action, kind: .primary)
        }
        ForEach(presentation.secondaryActions, id: \.self) { action in
            actionButton(action, kind: .tertiary)
        }
    }

    private func actionButton(_ action: DownloadTransferPresentation.Action, kind: VPButtonKind) -> some View {
        Button(role: action == .delete ? .destructive : nil) {
            perform(action)
        } label: {
            HStack(spacing: VPSpace.tight) {
                Image(systemName: action.icon).accessibilityHidden(true)
                Text(action == .checkFile && pending ? "Checking File…" : action.title)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(VPButtonStyle(kind: kind))
        .accessibilityLabel(action.accessibilityTitle)
        .disabled(!presentation.isEnabled(action, pending: pending, preparingPlayback: preparingPlayback))
    }
}
