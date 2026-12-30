import SwiftUI

struct SeriesWatchProgressPanel: View {
    let viewModel: DetailViewModel
    @State private var review: DetailWatchProgressEdit?
    @State private var notice: String?
    @State private var failed = false
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                SeriesWatchProgressContent(viewModel: viewModel, review: review, notice: notice, failed: failed,
                    isSaving: isSaving, onReview: requestReview, onConfirm: confirm, onCancel: cancel)
                    .padding(VPSpace.roomy)
                    .frame(maxWidth: 565)
                    .frame(maxWidth: .infinity)
            }
            .navigationTitle("Watch Progress")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Done").buttonStyle(VPBarButtonStyle(isText: true))
                }
            }
        }
    }

    private func requestReview(_ scope: DetailWatchProgressEdit.Scope, _ markWatched: Bool) {
        notice = nil
        failed = false
        review = viewModel.reviewWatchProgress(scope, markWatched: markWatched)
        if review == nil {
            notice = "This selection isn’t available. Choose a loaded episode or season and try again."
            failed = true
        }
    }

    private func confirm() {
        guard let review, !isSaving else { return }
        isSaving = true
        Task { @MainActor in
            let error = await viewModel.applyWatchProgress(review)
            notice = error ?? (review.markWatched ? "Marked as watched." : "Cleared watched marks.")
            failed = error != nil
            self.review = nil
            isSaving = false
        }
    }

    private func cancel() {
        guard !isSaving else { return }
        review = nil
        notice = nil
        failed = false
    }
}

struct SeriesWatchProgressContent: View {
    let viewModel: DetailViewModel
    let review: DetailWatchProgressEdit?
    let notice: String?
    let failed: Bool
    let isSaving: Bool
    let onReview: (DetailWatchProgressEdit.Scope, Bool) -> Void
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            if let notice {
                Label(notice, systemImage: failed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityIdentifier("detail.watchProgress.notice")
            }
            if let review {
                confirmation(review)
            } else {
                overview
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var overview: some View {
        let seasonEpisodes = viewModel.watchProgressSeasonEpisodes
        let tally = viewModel.seriesWatchTally
        return VStack(alignment: .leading, spacing: VPSpace.normal) {
            Text(viewModel.mediaItem?.title ?? "Watch Progress")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let episode = viewModel.selectedEpisode, episode.seasonNumber == viewModel.selectedSeason,
               !viewModel.isLoading(.seasonEpisodes) {
                let status = viewModel.currentWatchStatusState
                let hasMark = viewModel.currentWatchMarkIsSet
                let statusTitle = hasMark && status == .inProgress ? "Rewatch in Progress" : status.label
                group("Selected Episode", detail: "\(episode.displayTitle) · \(statusTitle)") {
                    action(.episode, markWatched: !hasMark, scopeTitle: episode.displayTitle)
                }
            } else {
                group("Selected Episode", detail: "Select an episode in the guide to update it.") { EmptyView() }
            }
            group(viewModel.watchProgressSeasonName,
                  detail: seasonEpisodes.isEmpty
                    ? (viewModel.isLoading(.seasonEpisodes)
                       ? "Loading the episode list…"
                       : "Episode list unavailable. Open a loaded season to change its watched marks.")
                    : countLabel(seasonEpisodes.filter { viewModel.isEpisodeWatched($0) }.count,
                                 total: seasonEpisodes.count, noun: "loaded episodes")) {
                if !seasonEpisodes.isEmpty {
                    scopeActions(.season, title: viewModel.watchProgressSeasonName)
                }
            }
            group("Entire Series", detail: countLabel(tally.watched, total: tally.total, noun: "regular episodes")) {
                scopeActions(.series, title: "Entire Series")
            }
        }
        .disabled(viewModel.isUpdatingWatchProgress)
    }

    private func countLabel(_ watched: Int, total: Int, noun: String) -> String {
        guard total > 0 else { return "Episode count unavailable" }
        return "\(watched) of \(max(total, watched)) \(noun) watched"
    }

    private func group<Content: View>(_ title: String, detail: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            content()
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .glassStroke(cornerRadius: VPRadius.card)
    }

    private func scopeActions(_ scope: DetailWatchProgressEdit.Scope, title: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) {
                action(scope, markWatched: true, scopeTitle: title)
                action(scope, markWatched: false, scopeTitle: title)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                action(scope, markWatched: true, scopeTitle: title)
                action(scope, markWatched: false, scopeTitle: title)
            }
        }
    }

    private func action(_ scope: DetailWatchProgressEdit.Scope, markWatched: Bool, scopeTitle: String) -> some View {
        let title = markWatched ? "Mark Watched" : "Clear Watched Marks"
        return Button {
            onReview(scope, markWatched)
        } label: {
            Label(title, systemImage: markWatched ? "checkmark.circle" : "checkmark.circle.badge.xmark")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered) // A light tint fills the capsule and hides its light text.
        .accessibilityLabel("\(title), \(scopeTitle)")
        .accessibilityHint("Shows what will change before you confirm.")
    }

    private func confirmation(_ edit: DetailWatchProgressEdit) -> some View {
        group(edit.actionTitle, detail: "\(edit.seriesTitle) · \(edit.scopeTitle)") {
            Text(edit.effect)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            if isSaving {
                ProgressView("Updating watch progress…")
            } else {
                actionReviewButtons(edit)
            }
        }
        .accessibilityIdentifier("detail.watchProgress.review")
    }

    private func actionReviewButtons(_ edit: DetailWatchProgressEdit) -> some View {
        let confirm = Button(role: edit.markWatched ? nil : .destructive, action: onConfirm) {
            Text(edit.actionTitle).frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("detail.watchProgress.confirm")
        let cancel = Button(role: .cancel, action: onCancel) {
            Text("Cancel").frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered) // A light tint fills the capsule and hides its light text.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) { confirm; cancel }
            VStack(alignment: .leading, spacing: VPSpace.tight) { confirm; cancel }
        }
    }
}
