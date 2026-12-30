import SwiftUI

/// First launch with no movie and TV catalog and no debrid account (journey J1, J2, J5):
/// one centred card, in the style of Library's empty state, that names what the
/// app needs and offers the setup wizard.
struct FirstRunSetupCard: View {
    static let title = "Set up VPStudio"
    static let message = "VPStudio needs a movie and TV catalog key to browse, a debrid account to stream, and search sources to find versions, which come with defaults."

    let onStartSetup: () -> Void
    let onConnectMetadata: () -> Void
    let onWatchDownloads: () -> Void
    var isDisabled = false

    var body: some View {
        VStack(spacing: VPSpace.roomy) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(VPColor.textPrimary)
                .frame(width: 68, height: 68)
                .background(VPColor.accentGradient.opacity(0.24), in: Circle())
                .accessibilityHidden(true)

            VStack(spacing: VPSpace.tight) {
                Text(Self.title)
                    .font(VPFont.title2)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(Self.message)
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
            }
            .multilineTextAlignment(.center)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)

            // One centred row when it fits; otherwise a centred stack (journey J42).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.snug) { buttons }
                VStack(spacing: VPSpace.snug) { buttons }
            }
            .disabled(isDisabled)
        }
        .padding(VPSpace.roomy)
        .frame(maxWidth: 760)
        .glassSurface(.rest, cornerRadius: VPRadius.surface)
        .accessibilityElement(children: .contain)
    }
}

extension FirstRunSetupCard {
    @ViewBuilder fileprivate var buttons: some View {
        Button("Start Setup", systemImage: "wand.and.stars", action: onStartSetup)
            .buttonStyle(VPButtonStyle(kind: .primary))
            .fixedSize()
            .accessibilityHint("Opens guided setup.")
        Button("Connect Catalog", systemImage: "link", action: onConnectMetadata)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .fixedSize()
            .accessibilityHint("Opens Movie & TV Metadata.")
        Button("Watch Downloads", systemImage: "play.rectangle", action: onWatchDownloads)
            .buttonStyle(VPButtonStyle(kind: .tertiary))
            .fixedSize()
            .accessibilityHint("Opens videos saved on this device without requiring a catalog.")
    }
}

/// A catalogue page opened with no movie and TV catalog (journey J3): the same
/// card and words as Home's setup card, with Connect Metadata opening the
/// Movie & TV Metadata sheet directly.
struct CatalogSetupCard: View {
    let onConnectMetadata: () -> Void
    let onWatchDownloads: () -> Void

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: MetadataSetupCopy.title, systemImage: "film")
                Text(DiscoverErrorPresentationPolicy.setupInlineMessage)
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: VPSpace.snug) {
                    Button("Connect Catalog", systemImage: "link", action: onConnectMetadata)
                        .buttonStyle(VPButtonStyle(kind: .primary))
                    Button("Watch Downloads", systemImage: "play.rectangle", action: onWatchDownloads)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityHint("Opens videos saved on this device without requiring a catalog.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum CatalogSetupPolicy {
    /// Home's first-launch card: no catalogue and, as far as this device knows, no debrid account.
    static func showsFirstRunSetup(lacksCatalog: Bool, hasDebridAccount: Bool?) -> Bool {
        lacksCatalog && hasDebridAccount == false
    }

    /// A catalogue page with no catalogue is titled for what was pressed on Home.
    static func pageTitle(for kind: DiscoverCatalogKind, lacksCatalog: Bool, loadedTitle: String) -> String {
        guard lacksCatalog else { return loadedTitle }
        switch kind {
        case .trendingMovies: return "Movies"
        case .trendingShows: return "TV Shows"
        default: return kind.title
        }
    }
}
