import SwiftUI

struct LoadingOverlay: View {
    let title: String
    var message: String?

    var body: some View {
        VStack(spacing: 10) {
            VPQuietLoadingRing(diameter: 40, tint: VPColor.textPrimary)
            Text(title)
                .font(.headline)
                .animation(nil, value: title)
            if let message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
    }
}

struct InlineLoadingStatusView: View {
    let title: String
    let usesVideoContrast: Bool

    init(title: String, usesVideoContrast: Bool = false) {
        self.title = title
        self.usesVideoContrast = usesVideoContrast
    }

    var body: some View {
        HStack(spacing: 10) {
            VPQuietLoadingRing(diameter: 20, tint: usesVideoContrast ? .white : VPColor.textPrimary)
            Text(title)
                .font(usesVideoContrast ? .subheadline.weight(.semibold) : .subheadline)
                .foregroundStyle(usesVideoContrast ? AnyShapeStyle(Color.white) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                .fixedSize(horizontal: false, vertical: true)
                .animation(nil, value: title)
        }
        .padding(12)
        .background {
            let shape = RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
            if usesVideoContrast {
                shape.fill(.black)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
    }
}

/// The one "catalog not set up" card, with the same words as Home and Search.
struct MetadataSetupCard: View {
    let purpose: MetadataSetupCopy.Purpose
    let onOpenSettings: () -> Void
    var onRetry: (() -> Void)? = nil

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                Text(MetadataSetupCopy.title)
                    .font(VPFont.title2)
                    .foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(MetadataSetupCopy.message(for: purpose))
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: VPSpace.tight) {
                    Button(MetadataSetupCopy.openSettingsTitle, systemImage: "link", action: onOpenSettings)
                        .buttonStyle(VPButtonStyle(kind: .primary))
                        .accessibilityIdentifier("metadataSetup.openSettings")
                    if let onRetry {
                        Button("Try Again", systemImage: "arrow.clockwise", action: onRetry)
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityIdentifier("metadataSetup.retry")
                    }
                }
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
    }
}

/// A title that could not load: what happened and Try Again, in the page.
struct DetailLoadFailureCard: View {
    let error: AppError
    let onRetry: () -> Void

    var body: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                Text("This title couldn’t open")
                    .font(VPFont.title2)
                    .foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(Self.message(for: error))
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityIdentifier("detail.failure.retry")
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
    }

    /// What happened, in the viewer's terms: no status codes, no request, no
    /// provider's own error text (candidate 49 showed "Server error (200):
    /// Error getting data." for a catalog that simply had no entry).
    static func message(for error: AppError) -> String {
        switch error {
        case .network(.offline):
            return "You’re offline. Connect to the internet, then try again."
        case .network(.timeout):
            return "The catalog took too long to answer. Try again in a moment."
        case .network(.unauthorized):
            return "The catalog didn’t accept its API key. Check Settings → Movie & TV Metadata, then try again."
        default:
            return "Its details couldn’t be loaded right now. Try again in a moment."
        }
    }
}

struct AppErrorInlineView: View {
    let error: AppError

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(error.errorDescription ?? "Something went wrong.")
                .font(.caption)
                .foregroundStyle(.red)
            if let suggestion = error.recoverySuggestion {
                Text(suggestion)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }
}

struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat
    var cornerRadius: CGFloat = 12

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color.secondary.opacity(0.2))
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }
}

/// One small activity cue per loading surface. When motion is reduced, only
/// the animated arc is removed; the visible status and layout stay in place.
struct VPQuietLoadingRing: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    let diameter: CGFloat
    var tint: Color = .white

    var body: some View {
        let lineWidth: CGFloat = diameter > 30 ? 3 : 2
        let arc = Circle().trim(from: 0, to: 0.27)
            .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        Circle()
            .strokeBorder(tint.opacity(0.16), lineWidth: lineWidth)
            .overlay {
                if VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion) {
                    arc
                } else {
                    MovingArc(arc: arc)
                }
            }
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
    }

    private struct MovingArc<Arc: View>: View {
        let arc: Arc
        @State private var spinning = false

        var body: some View {
            arc.rotationEffect(.degrees(spinning ? 360 : 0))
                .onAppear {
                    withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                        spinning = true
                    }
                }
        }
    }
}

struct VPQuietLoadingStatus: View {
    let title: LocalizedStringKey

    var body: some View {
        HStack(spacing: VPSpace.tight) {
            VPQuietLoadingRing(diameter: 18, tint: VPColor.textPrimary)
            Text(title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Skeleton placeholder mirroring `DiscoverView` — hero carousel + 3 MediaRow sections.
struct DiscoverSkeletonView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            VPQuietLoadingStatus(title: "Loading Discover…")
            SkeletonBlock(height: 320, cornerRadius: VPRadius.card)

            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 14) {
                    SkeletonBlock(width: 180, height: 20, cornerRadius: VPRadius.tag)
                    HStack(spacing: 14) {
                        ForEach(0..<5, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 8) {
                                SkeletonBlock(width: 140, height: 210, cornerRadius: VPRadius.control)
                                SkeletonBlock(width: 110, height: 14, cornerRadius: VPRadius.tag)
                                SkeletonBlock(width: 80, height: 12, cornerRadius: VPRadius.tag)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                }
            }
        }
        .padding()
    }
}

/// Keep the viewer's selection visible without starting a second artwork load
/// or offering actions for a season or saved position we haven't resolved yet.
struct DetailOpeningView: View {
    let preview: MediaPreview
    let action: DetailInitialAction

    var body: some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView(.vertical) {
                content.padding(.bottom, VPSpace.roomy)
            }
        }
        .environment(\.artworkDemandSuspended, true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var content: some View {
        if action == .browseEpisodes {
            VStack(alignment: .leading, spacing: SeriesDetailPresentationPolicy.contentSpacing) {
                DetailEpisodeGuideHeading(title: preview.title)
                status
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, VPSpace.roomy)
            .padding(.top, VPSpace.normal)
        } else {
            VStack(alignment: .leading, spacing: SeriesDetailPresentationPolicy.contentTopPadding) {
                DetailHeroHeader(artwork: .init(detail: nil, preview: preview),
                                 title: preview.title, mediaType: preview.type)
                status.padding(.horizontal, VPSpace.roomy)
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch action {
        case .chooseSources: VPQuietLoadingStatus(title: "Loading versions…")
        case .resumePlayback: VPQuietLoadingStatus(title: "Checking saved position…")
        case .playBestCached: VPQuietLoadingStatus(title: "Preparing to play…")
        case .browseEpisodes: VPQuietLoadingStatus(title: "Loading episodes…")
        case .none: VPQuietLoadingStatus(title: "Loading title details…")
        }
    }
}

/// Skeleton placeholder mirroring `LibraryView` — tab picker + 8-card grid.
struct LibrarySkeletonView: View {
    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 14)]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Tab picker skeleton
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in
                    SkeletonBlock(width: 80, height: 32, cornerRadius: VPRadius.tag)
                }
                Spacer()
            }
            .padding(.horizontal)

            // 8-card poster grid
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(0..<8, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBlock(height: 210, cornerRadius: VPRadius.control)
                        SkeletonBlock(width: 110, height: 14, cornerRadius: VPRadius.tag)
                        SkeletonBlock(width: 80, height: 12, cornerRadius: VPRadius.tag)
                    }
                }
            }
            .padding(.horizontal)
        }
        .padding(.top)
    }
}

/// Skeleton placeholder mirroring `SettingsView` — health card + 4 section row skeletons.
struct SettingsSkeletonView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Health card skeleton
            SkeletonBlock(height: 100, cornerRadius: VPRadius.control)
                .padding(.horizontal)

            // 4 section rows
            ForEach(0..<4, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    SkeletonBlock(width: 140, height: 18, cornerRadius: VPRadius.tag)
                    SkeletonBlock(height: 52, cornerRadius: VPRadius.chip)
                    SkeletonBlock(height: 52, cornerRadius: VPRadius.chip)
                }
                .padding(.horizontal)
            }
        }
        .padding(.top)
    }
}

/// Skeleton placeholder for the Explore/Search results grid.
struct ExploreSkeletonView: View {
    private let columns = [GridItem(.adaptive(minimum: 160, maximum: 200), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPQuietLoadingStatus(title: "Loading search results…")
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBlock(height: 240, cornerRadius: VPRadius.control)
                        SkeletonBlock(width: 120, height: 14, cornerRadius: VPRadius.tag)
                        SkeletonBlock(width: 80, height: 12, cornerRadius: VPRadius.tag)
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }
}

/// Inline error banner with icon, message, and retry button.
struct ExploreSearchFailurePresentation {
    let title: String
    let guidance: String

    init(error: AppError) {
        switch error {
        case .network(.server(let statusCode, _)) where (500...599).contains(statusCode):
            title = "The catalog isn’t responding"
            guidance = "Try again in a moment, or look for titles saved on this device."
        case .network(.offline):
            title = "You’re offline"
            guidance = "Check your connection to search online. You can still look for saved titles."
        case .network(.timeout):
            title = "The search took too long"
            guidance = "Try the same search again without changing your filters."
        case .network(.rateLimited):
            title = "The catalog needs a moment"
            guidance = "Wait briefly before retrying your search."
        case .network(.unauthorized):
            title = "The catalog didn’t allow this search"
            guidance = "Check the current catalog account or profile, then try again."
        default:
            title = error.requiresMetadataSetupAction ? MetadataSetupCopy.title : "Search couldn’t finish"
            guidance = error.errorDescription ?? "Try the search again."
        }
    }
}

struct ExploreErrorView: View {
    let error: AppError
    let onRetry: () -> Void
    var onOpenSettings: (() -> Void)? = nil
    var onSearchDevice: (() -> Void)? = nil

    var body: some View {
        let failure = ExploreSearchFailurePresentation(error: error)
        let canConnect = error.requiresMetadataSetupAction && onOpenSettings != nil
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text(failure.title)
                        .font(VPFont.title2)
                        .foregroundStyle(VPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(failure.guidance)
                        .font(VPFont.body)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FlowLayout(spacing: VPSpace.tight) {
                    if error.requiresMetadataSetupAction, let onOpenSettings {
                        Button("Connect Catalog", systemImage: "link", action: onOpenSettings)
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .accessibilityIdentifier("search.failure.connect")
                    }
                    Button("Retry Search", systemImage: "arrow.clockwise", action: onRetry)
                        .buttonStyle(VPButtonStyle(kind: canConnect ? .secondary : .primary))
                        .accessibilityHint("Repeats the current search with the same filters.")
                        .accessibilityIdentifier("search.failure.retry")
                    if let onSearchDevice {
                        Button("On This Device", systemImage: "internaldrive", action: onSearchDevice)
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityHint("Searches title information saved on this device.")
                            .accessibilityIdentifier("search.failure.onDevice")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("search.failure")
    }
}

/// Distinguish a filtered page with more catalog data from an exhausted search.
struct ExploreEmptyView: View {
    let query: String
    var canLoadMore = false
    var isLoadingMore = false
    var onLoadMore: (() -> Void)?
    var suggestedSearch: String?
    var onSearchSuggestion: ((String) -> Void)?

    var body: some View {
        if isLoadingMore {
            VStack(spacing: VPSpace.tight) {
                ProgressView("Checking more results…")
                Text(query).font(.subheadline).foregroundStyle(.secondary)
            }
        } else if canLoadMore, let onLoadMore {
            VPStateCard(
                systemImage: "sparkle.magnifyingglass",
                title: "No matches on the pages checked",
                message: "Check another catalog page for \"\(query)\" without changing your filters.",
                tint: .teal,
                actionTitle: "Check Next Page",
                action: onLoadMore
            )
        } else if let suggestedSearch, let onSearchSuggestion {
            VPStateCard(
                systemImage: "sparkle.magnifyingglass",
                title: "Did you mean?",
                message: suggestedSearch,
                tint: .teal,
                actionTitle: "Search Corrected Title",
                action: { onSearchSuggestion(suggestedSearch) }
            )
        } else {
            VPStateCard(
                systemImage: "sparkle.magnifyingglass",
                title: "Nothing matched \"\(query)\"",
                message: "Try a shorter title, switch the type filter, or clear a filter chip above to widen the search.",
                tint: .teal
            )
        }
    }
}

/// Compact loading indicator for the bottom of a paginated list.
struct PaginationLoadingView: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Loading more\u{2026}")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }
}

private struct AppErrorAlertModifier: ViewModifier {
    @Binding var error: AppError?
    let title: String
    let onRetry: (() -> Void)?

    func body(content: Content) -> some View {
        content.alert(title, isPresented: isPresentedBinding, actions: {
            if let onRetry, error?.recoverySuggestion != nil || error?.requiresMetadataSetupAction == true {
                Button("Retry") {
                    let retryAction = onRetry
                    error = nil
                    retryAction()
                }
            }
            Button("OK", role: .cancel) {
                error = nil
            }
        }, message: {
            Text(messageText)
        })
    }

    private var isPresentedBinding: Binding<Bool> {
        Binding(
            get: { error != nil },
            set: { isPresented in
                if !isPresented {
                    error = nil
                }
            }
        )
    }

    private var messageText: String {
        guard let error else { return "Unknown error." }
        let description = AppErrorAlertCopy.withoutRequests(error.errorDescription ?? "Something went wrong.")
        if let suggestion = error.recoverySuggestion, !suggestion.isEmpty {
            return "\(description)\n\n\(suggestion)"
        }
        return description
    }
}

enum AppErrorAlertCopy {
    /// An alert names the problem, never the request behind it: "Network
    /// error: HTTP 503 from https://api.…?auth_token=REDACTED" reads
    /// "Network error: HTTP 503". Tokens are redacted upstream; the provider's
    /// endpoint still isn't something to show a viewer.
    static func withoutRequests(_ text: String) -> String {
        // A URL ends at whitespace, a closing bracket, or sentence punctuation
        // followed by a space or the end; "from/to/at" goes with it only as a word.
        let url = #"[A-Za-z][A-Za-z0-9+.-]*://[^\s)\]>]*?(?=[.,;:!?]?(?:[\s)\]>]|$))"#
        let stripped = text.replacingOccurrences(of: #"(?:\s+(?:from|to|at))?\s*\(?"# + url + #"\)?"#,
                                                  with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,;")))
        return stripped.isEmpty ? "Something went wrong." : stripped
    }
}

extension View {
    func appErrorAlert(_ title: String = "Error", error: Binding<AppError?>, onRetry: (() -> Void)? = nil) -> some View {
        modifier(AppErrorAlertModifier(error: error, title: title, onRetry: onRetry))
    }
}
