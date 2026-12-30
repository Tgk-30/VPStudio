import SwiftUI

private extension FranchiseStory.Kind {
    var heading: String {
        switch self {
        case .character: "Characters"
        case .theme: "Storylines"
        case .prep: "Catch up"
        }
    }

    var symbol: String {
        switch self {
        case .character: "person.crop.circle"
        case .theme: "point.3.connected.trianglepath.dotted"
        case .prep: "film.stack"
        }
    }

    var tint: Color {
        switch self {
        case .character: VPColor.info
        case .theme: VPColor.accentLight
        case .prep: VPColor.success
        }
    }
}

private extension FranchiseStory {
    var stepCount: String { steps.count == 1 ? "1 step" : "\(steps.count) steps" }
}

struct FranchiseReturnCard: View {
    let visit: FranchiseVisit
    let guide: FranchiseGuide
    let resume: () async -> Void
    let forget: () -> Void
    @State private var returning = false
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.artworkDemandSuspended) private var suspended

    @ViewBuilder private var context: some View {
        let order = guide.orders.first { $0.id == visit.order.id }?.name ?? visit.order.name
        let details = [visit.isDestination ? "Then Watch" : nil, order, visit.storyName]
            .compactMap { $0 }.joined(separator: " · ")
        if visit.isDestination && !size.isAccessibilitySize {
            ViewThatFits(in: .horizontal) {
                Text(details).fixedSize()
                Text("Then Watch · \(order)")
            }
        } else {
            Text(details)
        }
    }

    private func portrait(_ url: URL) -> some View {
        SecureAsyncArtworkImage(url: url, maximumPixelSize: 256,
            cachedAlternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates,
            requestsEnabled: !suspended) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else {
                Image(systemName: visit.isDestination ? "flag.checkered" : visit.storyKind?.symbol ?? "list.number")
                    .font(.title).foregroundStyle(VPColor.accentLight)
            }
        }
        .frame(width: 68, height: 102)
        .background(VPColor.neutral.opacity(0.06))
        .clipShape(.rect(cornerRadius: VPRadius.chip))
        .accessibilityHidden(true)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button { returning = true } label: {
                HStack(spacing: 16) {
                    if !size.isAccessibilitySize, let url = visit.posterURL {
                        portrait(url)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Return to \(guide.name)", systemImage: "bookmark.fill")
                            .foregroundStyle(VPColor.accentLight).font(.subheadline.bold())
                        Text(visit.title).font(.title3.bold())
                        if let season = visit.entry.season {
                            Text(season == 0 ? "Specials" : "Season \(season)").font(.headline)
                        }
                        context.font(.callout).foregroundStyle(VPColor.textSecondary)
                    }
                    .multilineTextAlignment(.leading)
                    .lineLimit(size.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !size.isAccessibilitySize { Image(systemName: "chevron.forward").accessibilityHidden(true) }
                }
                .padding(16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(returning)
            .task(id: returning) {
                guard returning else { return }
                await resume()
                returning = false
            }
            .accessibilityHint("Go to this step in the watch order.")
            .accessibilityIdentifier("guide.return")
            Button(action: forget) {
                Image(systemName: "xmark").font(.headline)
                    .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove this guide shortcut")
            .accessibilityIdentifier("guide.return.remove")
        }
        .background(LinearGradient(colors: [VPColor.accentLight.opacity(0.15), VPColor.neutral.opacity(0.05)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(.rect(cornerRadius: VPRadius.card))
        .overlay(RoundedRectangle(cornerRadius: VPRadius.card).strokeBorder(VPColor.accentLight.opacity(0.22)))
    }
}

/// The full order stays on the page. Preview one path from each group, with
/// all published paths reachable even at accessibility text sizes.
struct FranchiseStoryShelf: View {
    let stories: [FranchiseStory]
    let select: (String) -> Void
    @State private var showingAll = false
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let samples = FranchiseStory.Kind.allCases.compactMap { kind in stories.first { $0.kind == kind } }
        VStack(alignment: .leading, spacing: 10) {
            Button { showingAll = true } label: {
                HStack {
                    Text("Story paths").font(.headline)
                    Text("\(stories.count)").font(.subheadline.monospacedDigit()).foregroundStyle(VPColor.textSecondary)
                    Image(systemName: "chevron.forward").font(.subheadline)
                }
                .frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Browse all story paths, \(stories.count)")
            .accessibilityIdentifier("guide.paths.all")
            if !size.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        ForEach(samples) { story in
                            Button { select(story.id) } label: { FranchiseStoryCard(story: story) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Open this watch order.")
                        }
                    }
                    Text(samples.map(\.name).joined(separator: "  ·  "))
                        .font(.callout).foregroundStyle(VPColor.textSecondary)
                }
            }
        }
        .sheet(isPresented: $showingAll) { FranchiseStoryPicker(stories: stories, select: select) }
    }
}

struct FranchiseStoryCard: View {
    let story: FranchiseStory

    var body: some View {
        let color = story.kind.tint
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: story.kind.symbol).foregroundStyle(color)
                Text(story.kind.heading)
                Spacer(minLength: 4)
                Text(story.stepCount).foregroundStyle(VPColor.textSecondary)
            }
            .font(.subheadline.weight(.medium))
            Text(story.name).font(.headline).multilineTextAlignment(.leading)
                .lineLimit(2, reservesSpace: true)
        }
        .padding(16)
        .frame(minWidth: 220, idealWidth: 240, maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [color.opacity(0.19), VPColor.neutral.opacity(0.055)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(.rect(cornerRadius: VPRadius.card))
        .overlay(RoundedRectangle(cornerRadius: VPRadius.card).strokeBorder(color.opacity(0.24)))
        .contentShape(.rect(cornerRadius: VPRadius.card))
        .accessibilityElement(children: .combine)
    }
}

private struct FranchiseStoryPicker: View {
    let stories: [FranchiseStory]
    let select: (String) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let matches = FranchiseStory.matching(stories, query: search)
        NavigationStack {
            List {
                ForEach(FranchiseStory.Kind.allCases, id: \.self) { kind in
                    let group = matches.filter { $0.kind == kind }
                    if !group.isEmpty {
                        Section(kind.heading) {
                            ForEach(group) { story in
                                Button {
                                    dismiss()
                                    select(story.id)
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: kind.symbol).foregroundStyle(kind.tint).accessibilityHidden(true)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(story.name).font(.headline)
                                            Text(story.stepCount).font(.subheadline).foregroundStyle(VPColor.textSecondary)
                                        }
                                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.forward").accessibilityHidden(true)
                                    }
                                    .frame(minHeight: 52)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if matches.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .searchable(text: $search, prompt: "Find a character, story or title")
            .navigationTitle("Story Paths")
            .toolbar { ToolbarItem(placement: .cancellationAction) { VPDismissButton("Cancel").buttonStyle(VPBarButtonStyle(isText: true)) } }
        }
    }
}

struct FranchiseStoryHeading: View {
    let story: FranchiseStory

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(story.kind.heading) · \(story.stepCount)", systemImage: story.kind.symbol)
                .font(.subheadline.bold()).foregroundStyle(story.kind.tint)
            Text(story.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let summary = story.summary {
                Text(verbatim: summary).font(.callout).foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
