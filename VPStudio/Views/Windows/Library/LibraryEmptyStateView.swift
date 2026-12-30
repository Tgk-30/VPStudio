import SwiftUI

struct LibraryEmptyStateView: View {
    let listType: LibraryEmptyStateCTAPolicy.ListType
    var onCTAAction: ((LibraryEmptyStateCTAPolicy.CTAAction) -> Void)?

    var body: some View {
        let action = LibraryEmptyStateCTAPolicy.ctaAction(for: listType)
        VStack(spacing: VPSpace.roomy) {
            Image(systemName: LibraryEmptyStateCTAPolicy.icon(for: listType))
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(VPColor.textPrimary)
                .frame(width: 68, height: 68)
                .background(VPColor.accentGradient.opacity(0.24), in: Circle())
                .accessibilityHidden(true)

            VStack(spacing: VPSpace.tight) {
                Text(LibraryEmptyStateCTAPolicy.title(for: listType))
                    .font(VPFont.title2)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(LibraryEmptyStateCTAPolicy.description(for: listType))
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
            }
            .multilineTextAlignment(.center)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)

            if action != .none, let onCTAAction {
                Button(LibraryEmptyStateCTAPolicy.ctaLabel(for: listType)) { onCTAAction(action) }
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityIdentifier("library.empty.action")
            }
        }
        .padding(VPSpace.roomy)
        .frame(maxWidth: 520)
        .glassSurface(.rest, cornerRadius: VPRadius.surface)
    }
}
