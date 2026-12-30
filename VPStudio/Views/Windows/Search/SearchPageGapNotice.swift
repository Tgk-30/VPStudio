import SwiftUI

struct SearchPageFailureNotice: View {
    let error: AppError
    var context: String? = nil
    let onRetry: () -> Void
    var onSearchDevice: (() -> Void)? = nil

    var body: some View {
        Group {
            if let onSearchDevice {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    message
                    FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                        retryButton
                        action("On This Device", symbol: "internaldrive", perform: onSearchDevice)
                            .accessibilityHint("Searches title information saved on this device.")
                            .accessibilityIdentifier("search.pagination.onDevice")
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        message.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        retryButton.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: VPSpace.tight) {
                        message
                        retryButton
                    }
                }
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .accessibilityIdentifier("search.pagination.failure")
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("Couldn’t load more results")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let context {
                Text(context)
                    .font(.subheadline.weight(.medium))
            }
            Text(SearchErrorPresentationPolicy.displayMessage(for: error))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var retryButton: some View {
        action("Retry Page", symbol: "arrow.clockwise", perform: onRetry)
            .accessibilityHint("Retries the next page without starting the search over.")
            .accessibilityIdentifier("search.pagination.retry")
    }

    private func action(_ title: LocalizedStringKey, symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
    }
}

struct SearchPageGapNotice: View {
    let onContinue: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                continueButton.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                message
                continueButton
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: VPRadius.card))
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("No new titles on the last few pages").font(.headline)
            Text("You can keep looking with the same filters.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var continueButton: some View {
        Button(action: onContinue) {
            Label("Keep Looking", systemImage: "arrow.down")
                .padding(.horizontal, VPSpace.tight)
                .frame(minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Looks through more pages without clearing your current results.")
    }
}
