import SwiftUI

/// Replaces the passive spinner during a sustained stall. Only the capsule
/// receives input; the rest of the picture keeps its normal gestures.
struct PlayerBufferingRecoveryButton: View {
    let offer: PlayerBufferingPolicy.Recovery
    var status = "Still buffering"
    let onChoose: (PlayerBufferingPolicy.Recovery) -> Void

    var body: some View {
        Button { onChoose(offer) } label: {
            ViewThatFits(in: [.horizontal, .vertical]) {
                content(offer.title, withStatus: true).fixedSize()
                content(offer.title).fixedSize()
                if offer.finder != nil { content("Find Versions").fixedSize() }
                HStack(spacing: VPSpace.tight) {
                    VPQuietLoadingRing(diameter: 18)
                    Text("Versions").font(.headline)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .fixedSize()
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 52, height: 52)
            }
            .foregroundStyle(.white)
            .background(.black.opacity(0.92), in: VPPillShape())
            .overlay { VPPillShape().strokeBorder(.white.opacity(0.25)) }
            .contentShape(VPPillShape())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel(offer.title)
        .accessibilityValue(status)
        .accessibilityHint(offer.finder == nil
            ? "Review other copies before switching."
            : "Search for ready copies without closing this video.")
        .accessibilityIdentifier("player.buffering.versions")
    }

    private func content(_ title: String, withStatus: Bool = false) -> some View {
        HStack(spacing: VPSpace.snug) {
            VPQuietLoadingRing(diameter: 20)
            VStack(alignment: .leading, spacing: 2) {
                if withStatus {
                    Text(status).font(.caption).foregroundStyle(.white.opacity(0.82))
                }
                Text(title).font(.headline)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.bold))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .frame(minHeight: VPSpace.minTapTarget)
    }
}

/// The delayed offer owns input only on the buttons. A fixed stream with no
/// other copy keeps the ordinary passive status, even if it uses AVPlayer.
struct PlayerBufferingRecoveryActions: View {
    let offer: PlayerBufferingPolicy.Recovery
    let status: String
    let onReview: (PlayerBufferingPolicy.Recovery) -> Void
    #if os(visionOS)
    var quality: PlayerStreamingQuality.Item?
    var isCurrent: () -> Bool = { false }
    @State private var applied: PlayerStreamingQuality.Item.Reduction?
    #endif

    var body: some View {
        #if os(visionOS)
        if let quality, offer.qualityItemID == quality.id {
            Group {
                if let applied, quality.canUndo(applied) {
                    actions(for: applied, undo: true)
                } else if let reduction = quality.suggestedReduction {
                    actions(for: reduction, undo: false)
                } else {
                    fallback
                }
            }
            .task(id: quality.id) {
                guard isCurrent(), !Task.isCancelled else { return }
                await quality.loadChoices()
            }
        } else {
            fallback
        }
        #else
        fallback
        #endif
    }

    @ViewBuilder private var fallback: some View {
        if offer.canReviewVersions {
            PlayerBufferingRecoveryButton(offer: offer, status: status, onChoose: onReview)
        } else {
            InlineLoadingStatusView(title: status, usesVideoContrast: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(status)
                .allowsHitTesting(false)
        }
    }

    #if os(visionOS)
    @discardableResult
    func choose(_ reduction: PlayerStreamingQuality.Item.Reduction, undo: Bool) -> Bool {
        guard let quality, offer.qualityItemID == quality.id, isCurrent() else { return false }
        return quality.changeLimit(reduction, undo: undo)
    }

    func actions(for reduction: PlayerStreamingQuality.Item.Reduction, undo: Bool) -> some View {
        let title = undo ? "Undo \(reduction.label) limit" : "Limit to \(reduction.label)"
        return HStack(spacing: VPSpace.tight) {
            Button {
                if choose(reduction, undo: undo) { applied = undo ? nil : reduction }
            } label: {
                ViewThatFits(in: [.horizontal, .vertical]) {
                    HStack(spacing: VPSpace.snug) {
                        VPQuietLoadingRing(diameter: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(status).font(.caption).foregroundStyle(.white.opacity(0.82))
                            Text(title).font(.headline)
                        }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 8)
                    .fixedSize()
                    Text(title).font(.headline).padding(.horizontal, 18).fixedSize()
                    HStack(spacing: 5) {
                        Image(systemName: undo ? "arrow.uturn.backward" : "arrow.down")
                            .font(.system(size: 18, weight: .semibold))
                        Text(undo ? "Undo" : reduction.label).font(.headline)
                    }
                    .padding(.horizontal, 12).fixedSize()
                    Image(systemName: undo ? "arrow.uturn.backward" : "arrow.down.to.line")
                        .font(.title2)
                }
                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                .foregroundStyle(.white)
                .background(.black.opacity(0.92), in: VPPillShape())
                .overlay { VPPillShape().strokeBorder(.white.opacity(0.25)) }
                .contentShape(VPPillShape())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel(title)
            .accessibilityValue(status)
            .accessibilityHint(undo ? "Restores the previous streaming quality preference."
                : "Requests a lower resolution for this video without switching versions.")
            .accessibilityIdentifier("player.buffering.quality")
            .layoutPriority(1)

            if offer.canReviewVersions {
                Button { onReview(offer) } label: {
                    ViewThatFits(in: .horizontal) {
                        Label(offer.title, systemImage: "rectangle.stack")
                            .font(.headline).padding(.horizontal, 20).fixedSize()
                        Image(systemName: "rectangle.stack").font(.system(size: 22, weight: .semibold))
                    }
                    .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.92), in: VPPillShape())
                    .overlay { VPPillShape().strokeBorder(.white.opacity(0.25)) }
                    .contentShape(VPPillShape())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(offer.title)
                .accessibilityIdentifier("player.buffering.versions")
                .help(offer.title)
            }
        }
    }
    #endif
}
