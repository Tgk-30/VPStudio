import SwiftUI

/// Saved sign-ins, the privacy mode or both could not be read. One card above the page, on every tab.
struct SecretStorageNotice: View {
    /// Set while the saved sign-ins can't be read.
    let message: String?
    /// Set while the privacy mode can't be read.
    var privacyMode: String? = nil
    let isRetrying: Bool
    let isActive: Bool
    let onRetry: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                text.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                retryButton
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                text
                retryButton
            }
        }
        .padding(.horizontal, VPSpace.normal)
        .padding(.vertical, VPSpace.tight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .glassStroke(cornerRadius: VPRadius.card)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser.secretStorageNotice")
        .onChange(of: isActive) { _, active in
            if active { onRetry() }
        }
    }

    private var title: String {
        guard privacyMode != nil else { return "Saved sign-ins can’t be read" }
        return message == nil ? "Privacy mode can’t be read" : "Saved sign-ins and privacy mode can’t be read"
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label(title, systemImage: "lock.fill")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach([message, privacyMode].compactMap { $0 }, id: \.self) { line in
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var retryButton: some View {
        Button(isRetrying ? "Trying Again…" : "Try Again", action: onRetry)
            .buttonStyle(VPButtonStyle(kind: .primary))
            .disabled(isRetrying)
            .accessibilityIdentifier("browser.secretStorageNotice.retry")
    }
}
