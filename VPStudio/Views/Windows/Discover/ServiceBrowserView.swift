import SwiftUI

/// A streaming service as its own mark. The JustWatch logo TMDB lists with
/// the provider leads; the name stays as a caption and the accessible label,
/// and is the whole tile when no logo is listed or it can't be loaded.
struct ServiceTile: View {
    let title: String
    var logo: URL? = nil
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    private var tint: Color {
        switch title {
        case "Netflix": Color(red: 0.86, green: 0.08, blue: 0.18)
        case "Disney+": Color(red: 0.01, green: 0.65, blue: 0.72)
        case "Hulu": Color(red: 0.14, green: 0.74, blue: 0.38)
        case "HBO Max": Color(red: 0.51, green: 0.32, blue: 0.92)
        case "Paramount+": Color(red: 0.1, green: 0.36, blue: 0.98)
        case "Prime Video": .cyan
        case "Crunchyroll": .orange
        case "Peacock": .pink
        case "Apple TV+": .white
        default: VPColor.accentLight
        }
    }

    var body: some View {
        Button(action: open) {
            Group {
                if let logo {
                    SecureAsyncArtworkImage(url: logo, maximumPixelSize: 300) { phase in
                        if let image = phase.image { mark(image) } else if case .failure = phase { name } else { pending }
                    }
                } else {
                    name
                }
            }
            .clipShape(.rect(cornerRadius: VPRadius.card))
            .overlay(RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous).strokeBorder(.white.opacity(0.15)))
            .contentShape(.rect(cornerRadius: VPRadius.card))
        }
        .buttonStyle(.plain)
        .contentShape(.interaction, Rectangle())
        #if os(visionOS)
        .hoverEffect(.highlight)
        #else
        .vpInteractive()
        #endif
        .accessibilityLabel(title)
        .accessibilityHint("Browse this catalog in VPStudio.")
    }

    private var markSide: CGFloat { size.isAccessibilitySize ? 96 : 84 }

    /// At accessibility sizes, two compact tiles per row instead of a full-width band each.
    static let accessibilityColumns = [GridItem(.flexible(), spacing: 16, alignment: .top),
                                       GridItem(.flexible(), spacing: 16, alignment: .top)]

    /// The logo itself, over a soft wash of its own colors. The mark already
    /// carries the name, so it is not printed again; the button's label says it.
    private func mark(_ image: Image) -> some View {
        image.resizable().scaledToFill()
            .frame(width: markSide, height: markSide)
            .clipShape(.rect(cornerRadius: markSide * 0.24))
            .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 132)
        .background {
            ZStack {
                Color(red: 0.038, green: 0.051, blue: 0.10)
                image.resizable().scaledToFill().blur(radius: 36).opacity(0.75)
                LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    /// While the logo loads: its place held, and the name already readable,
    /// so a slow image server never leaves a blank tile.
    private var pending: some View {
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: markSide * 0.24).fill(.white.opacity(0.08))
                .frame(width: markSide, height: markSide)
            Text(title).font(.callout.weight(.semibold)).lineLimit(size.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.88))
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 132)
        .background(Color(red: 0.038, green: 0.051, blue: 0.10))
    }

    private var name: some View {
        Text(title)
            .font(.title3.bold()).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 132)
            .background {
                ZStack {
                    Color(red: 0.038, green: 0.051, blue: 0.10)
                    LinearGradient(colors: [tint.opacity(0.47), tint.opacity(0.08)], startPoint: .topTrailing, endPoint: .bottomLeading)
                    Circle().stroke(tint.opacity(0.36), lineWidth: 1.5)
                        .scaleEffect(2.1).offset(x: 32, y: -48)
                }
            }
    }
}

/// A Disney+-style universe banner: the most popular listed title's backdrop
/// with the universe name. Without art it keeps a plain card that still opens.
struct UniverseCard: View {
    /// Card art stays in the thumbnail cache, so a page of banners never
    /// evicts Home's featured backdrop from the large-artwork budget.
    static let artPixels = MediaCardPresentation.continueWatching.maximumPixelSize
    let universe: ServiceUniverse
    let showcase: MediaPreview?
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Button(action: open) {
            Group {
                if size.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 0) {
                        picture.frame(maxWidth: .infinity).frame(height: 236)
                        caption.frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(red: 0.038, green: 0.051, blue: 0.10))
                    }
                } else {
                    picture
                        .overlay {
                            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.88), location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .overlay(alignment: .bottomLeading) { caption }
                        .aspectRatio(16 / 9, contentMode: .fit)
                }
            }
            .clipShape(.rect(cornerRadius: VPRadius.card))
            .overlay(RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous).strokeBorder(.white.opacity(0.16)))
            .contentShape(.rect(cornerRadius: VPRadius.card))
        }
        .buttonStyle(.plain)
        .contentShape(.interaction, Rectangle())
        #if os(visionOS)
        .hoverEffect(.highlight)
        #else
        .vpInteractive()
        #endif
        .accessibilityLabel(universe.name)
        .accessibilityValue(universe.credit)
        .accessibilityHint("Show \(universe.name) titles on this service.")
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(universe.name).font(.title.bold())
            Text(universe.credit).font(.subheadline.weight(.medium)).opacity(0.82)
        }
        .foregroundStyle(.white).multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
    }

    private var picture: some View {
        Color(red: 0.038, green: 0.051, blue: 0.10)
            .overlay {
                LinearGradient(colors: [VPColor.accentLight.opacity(0.42), VPColor.accentLight.opacity(0.04)],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
            }
            .overlay {
                if let url = showcase?.backdropURL ?? showcase?.posterURL {
                    CatalogBackdropArtwork(url: url, maximumPixelSize: Self.artPixels, requestsEnabled: true) { image in
                        if let image { image.resizable().scaledToFill() }
                    }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

struct ServiceShelf: View {
    @Bindable var browser: ServiceBrowser
    let configure: () -> Void
    /// The page's margin around this shelf. The row of tiles reaches across it to the window's
    /// edge, as the poster rows do; inside it the last tile was cut in the middle of the page.
    var edgeMargin: CGFloat = 0
    let open: (ServiceBrowser.Screen) -> Void
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading.fixedSize()
                    Spacer()
                    shortcuts.fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) { heading; shortcuts }
            }
            if browser.tmdb == nil {
                tiles(FranchiseBrand.all) { brand in
                    ServiceTile(title: brand.id) {
                        open(.franchises)
                        if browser.screen == .franchises { browser.brandID = brand.id }
                    }
                }
                // A quiet link, not a pill in the middle of Home.
                Button(action: configure) {
                    HStack(spacing: VPSpace.micro) {
                        Text("Set up TMDB for regional listings")
                        Image(systemName: "chevron.forward").font(.caption2.weight(.bold)).accessibilityHidden(true)
                    }
                    .font(.footnote.weight(.medium)).foregroundStyle(VPColor.textSecondary)
                    .frame(minHeight: VPSpace.minTapTarget).contentShape(.rect)
                }
                .buttonStyle(.plain)
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
            } else if !browser.services.isEmpty {
                tiles(browser.services) { service in
                    ServiceTile(title: service.name, logo: service.logoURL) { open(.service(service)) }
                }
            }
            if browser.tmdb != nil {
                CatalogStatus(browser: browser, section: .services, empty: browser.services.isEmpty,
                              message: "No services listed for \(browser.region.title).")
                Text("Listings for \(browser.region.title) · JustWatch via TMDB")
                    .font(.footnote).foregroundStyle(VPColor.textSecondary)
            }
        }
        .task(id: "\(browser.revision)-\(scene)") {
            guard scene == .active, browser.screen == .home else { return }
            await browser.load(.services)
        }
    }

    @ViewBuilder private func tiles<Item: Identifiable>(_ items: [Item], @ViewBuilder tile: @escaping (Item) -> ServiceTile) -> some View where Item.ID == String {
        if size.isAccessibilitySize {
            LazyVGrid(columns: ServiceTile.accessibilityColumns, spacing: 16) {
                ForEach(items.prefix(4)) { tile($0) }
            }
        } else {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(items.prefix(14)) { tile($0).frame(width: 188) }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, edgeMargin, for: .scrollContent)
            .scrollPosition(id: $browser.shelfAnchor)
            .scrollIndicators(.hidden)
            .padding(.horizontal, -edgeMargin)
        }
    }

    private var heading: some View {
        // The same heading as Home's poster rows ("Top 10 Movies"), journey J17.
        Text(browser.tmdb == nil ? "Franchise Guides" : "Browse by Service")
            .font(MediaRowHeaderStyle.title).foregroundStyle(VPColor.textPrimary).accessibilityAddTraits(.isHeader)
    }

    /// Text links in the rows' "See All ›" style, not two large buttons (journey J17).
    @ViewBuilder private var shortcuts: some View {
        VPSeeAllLink(title: "Watch Orders", accessibilityLabel: "Watch Orders") { open(.franchises) }
        if browser.tmdb != nil {
            VPSeeAllLink(title: "All Services", accessibilityLabel: "All Services") { open(.directory) }
        }
    }
}

private struct CatalogStatus: View {
    let browser: ServiceBrowser
    let section: ServiceBrowser.Section
    let empty: Bool
    let message: String

    var body: some View {
        if browser.loading.contains(section) {
            ProgressView().controlSize(.small).accessibilityLabel("Updating catalog")
        } else if browser.failures.contains(section) {
            VStack(alignment: .leading, spacing: 8) {
                Text(empty ? "Couldn’t load this list." : "Couldn’t update this list. Showing earlier results.")
                Button("Try Again") {
                    Task { await browser.load(section, force: true, more: section == .titles && browser.retryPage) }
                }
            }
        } else if empty, browser.hasLoaded(section) {
            Text(message).foregroundStyle(VPColor.textSecondary)
        }
    }
}

struct ServiceBrowserView: View {
    @Bindable var browser: ServiceBrowser
    let online: Bool
    let showDetail: (DiscoverDetailRoute) -> Bool
    @Environment(AppState.self) private var appState
    @State private var checkedVisit: FranchiseVisit?
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.scenePhase) private var scene
    @State private var showCredits = false
    @State private var showStudios = false

    private var title: String {
        switch browser.screen {
        case .home: "Home"
        case .directory: "All Services"
        case .service(let service): service.name
        case .universe(_, let universe): universe.name
        case .franchises: "Watch Orders"
        case .guide(let guide): guide.name
        }
    }

    private var work: String {
        "\(browser.revision)-\(browser.mediaType.rawValue)-\(browser.sort.id)-\(browser.studio?.id ?? 0)-\(browser.orderID)-\(online)-\(scene)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                // The app's drawn back button (VPNavigationTitleModifier), not a borderless glyph (journey J17).
                Button { browser.back() } label: {
                    Image(systemName: "chevron.backward").modifier(VPBarButtonFace(side: .leading))
                }
                .buttonStyle(.plain)
                .vpInteractive()
                .accessibilityLabel(browser.storyID == nil ? "Back" : "Back to watch order")
                .keyboardShortcut(.cancelAction)
                if case .service(let service) = browser.screen, let logo = service.logoURL {
                    SecureAsyncArtworkImage(url: logo, maximumPixelSize: 300) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill().frame(width: 52, height: 52).clipShape(.rect(cornerRadius: VPRadius.chip))
                        }
                    }
                    .accessibilityHidden(true)
                }
                // The standard page heading.
                VPPageHeading(title: title)
                Spacer()
                if online {
                    Button { Task { await browser.refresh(force: true) } } label: {
                        Image(systemName: "arrow.clockwise").modifier(VPBarButtonFace(side: .trailing))
                    }
                    .buttonStyle(.plain)
                    .vpInteractive()
                    .disabled(!browser.loading.isEmpty || browser.opening != nil)
                    .accessibilityLabel("Refresh catalog")
                }
                Button { showCredits = true } label: { Image(systemName: "info.circle").modifier(VPBarButtonFace(side: .trailing)) }
                    .buttonStyle(.plain)
                    .vpInteractive()
                    .accessibilityLabel("Catalog sources")
            }
            if !online {
                ContentUnavailableView("You’re offline", systemImage: "wifi.slash",
                                       description: Text("Go back to Home to watch downloads."))
            } else {
                Group {
                    switch browser.screen {
                    case .home: EmptyView()
                    case .directory: directory
                    case .service(let service): catalog(service)
                    case .universe(let service, let universe): hub(universe, in: service)
                    case .franchises: allGuides
                    case .guide(let guide): timeline(guide)
                    }
                }
                .id(browser.screen)
            }
        }
        .padding(.horizontal, 32).padding(.top, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(VPColor.textPrimary)
        .background { ServicePageBackground() }
        .task(id: work) {
            guard online, scene == .active else { return }
            await browser.refresh()
        }
        .task(id: "\(work)-\(browser.visitID?.uuidString ?? "")") {
            checkedVisit = nil
            guard online, scene == .active, let id = browser.visitID else { return }
            let visit = await browser.verifiedVisit(id, privacy: guidePrivacy)
            if !Task.isCancelled { checkedVisit = visit }
        }
        .task(id: browser.openingID) {
            guard online, scene == .active, let item = browser.opening else { return }
            await browser.resolve(item, privacy: guidePrivacy) { route in
                online && scene == .active && showDetail(route)
            }
        }
        .onChange(of: scene) {
            if scene != .active { browser.opening = nil; checkedVisit = nil }
        }
        .onChange(of: online) {
            if !online { browser.opening = nil; showStudios = false }
        }
        .sheet(isPresented: $showStudios) {
            if case .service(let service) = browser.screen, let tmdb = browser.tmdb {
                CatalogStudioPicker(service: service, tmdb: tmdb, selection: $browser.studio)
            }
        }
        .sheet(isPresented: $showCredits) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Catalog sources").font(.title.bold())
                Text("Regional listings from JustWatch via TMDB. Use Release Region in Settings to change markets. Service names organize titles, not playback sources.")
                Text("Watch orders are curated by Watch Order. Guides can include titles outside a service’s current lineup. Opening a guide or title requests its public ID, not your viewing history.")
                if case .guide(let guide) = browser.screen {
                    Text(verbatim: "https://watchlist.wxlter.dev/en/f/\(guide.id)")
                        .textSelection(.enabled).font(.callout)
                }
                Text(OpenSourceLicences.tmdbNotice).font(.footnote)
                Button("Done") { showCredits = false }.buttonStyle(VPBarButtonStyle(isText: true))
            }.padding(32)
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 320 : (browser.tmdb != nil && browser.screen == .franchises ? 260 : 208)),
                  spacing: 16, alignment: .top)]
    }

    private var directory: some View {
        let rows = browser.services.filter { $0.matches(browser.serviceSearch) }
        return VStack(alignment: .leading) {
            Text("\(browser.region.title) · JustWatch via TMDB").foregroundStyle(VPColor.textSecondary)
            TextField("Find a streaming service", text: $browser.serviceSearch, prompt: .fieldPrompt("Find a streaming service")).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVGrid(columns: size.isAccessibilitySize ? ServiceTile.accessibilityColumns : columns, spacing: 16) {
                    ForEach(rows) { service in
                        ServiceTile(title: service.name, logo: service.logoURL) { browser.open(.service(service)) }
                    }
                }.scrollTargetLayout()
                CatalogStatus(browser: browser, section: .services, empty: rows.isEmpty,
                              message: "No matching services in \(browser.region.title).")
                Color.clear.frame(height: 72)
            }.scrollPosition(id: $browser.directoryAnchor)
        }
    }

    private func guidePrivacy() async -> PlaybackTrackingAuthority? {
        try? await appState.settingsManager.playbackTrackingAuthority()
    }

    private var lastVisit: FranchiseVisit? {
        guard scene == .active, let checkedVisit, checkedVisit.id == browser.visitID else { return nil }
        return checkedVisit
    }

    @ViewBuilder private func returnCard(_ visit: FranchiseVisit) -> some View {
        if let guide = visit.guide(in: browser.franchises) {
            FranchiseReturnCard(visit: visit, guide: guide) {
                guard visit.id == lastVisit?.id, online else { return }
                await browser.returnToVisit(visit.id, privacy: guidePrivacy)
            } forget: {
                if visit.id == browser.visitID { browser.forgetVisit() }
            }
            .id(visit.id)
        }
    }

    private var allGuides: some View {
        let sections = FranchiseBrand.sections(in: browser.franchises, brandID: browser.brandID, search: browser.franchiseSearch)
        let shortcut = lastVisit.flatMap { visit in
            sections.contains { $0.guides.contains { $0.id == visit.guideID } } ? visit : nil
        }
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { brandPicker.fixedSize(); guideSearch.frame(minWidth: 280) }
                VStack(alignment: .leading) { brandPicker; guideSearch }
            }
            Text("Browse by brand, regardless of region. These are guides, not availability listings.")
                .font(.footnote).foregroundStyle(VPColor.textSecondary)
            if let shortcut, !size.isAccessibilitySize { returnCard(shortcut) }
            ScrollView {
                if let shortcut, size.isAccessibilitySize { returnCard(shortcut).padding(.bottom, 14) }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(sections) { group in
                        Section {
                            ForEach(group.guides) { guide in
                                if browser.tmdb != nil {
                                    GuideBanner(guide: guide, art: browser.guideArt[guide.id], width: nil,
                                                load: { await browser.loadGuideArt(guide) }) { browser.open(.guide(guide)) }
                                } else {
                                    guideButton(guide)
                                }
                            }
                        } header: {
                            if !group.id.isEmpty {
                                Text(group.id).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                }.scrollTargetLayout()
                CatalogStatus(browser: browser, section: .franchises, empty: sections.isEmpty, message: "No matching franchises. Try All Brands or change the search.")
                Text("Guides by Watch Order").foregroundStyle(VPColor.textSecondary).padding(.bottom, 72)
            }.scrollPosition(id: $browser.guideAnchor)
        }
    }

    private var brandPicker: some View {
        VPPicker("Brand", selection: $browser.brandID) {
            Text("All Brands").tag(nil as String?)
            ForEach(FranchiseBrand.all) { Text($0.id).tag(Optional($0.id)) }
        }
        .pickerStyle(.menu)
        .onChange(of: browser.brandID) { browser.franchiseSearch = "" }
    }

    private var guideSearch: some View {
        let title: LocalizedStringKey = browser.brandID == nil ? "Find a franchise, brand or studio" : "Find a franchise"
        return TextField(title, text: $browser.franchiseSearch, prompt: .fieldPrompt(title))
            .textFieldStyle(.roundedBorder)
    }

    private func guideButton(_ guide: FranchiseGuide) -> some View {
        Button { browser.open(.guide(guide)) } label: {
            HStack {
                Text(guide.name).font(.headline).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(VPColor.textSecondary)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(VPColor.neutral.opacity(0.08), in: .rect(cornerRadius: VPRadius.control))
        }.buttonStyle(.plain).accessibilityHint("Show watch orders.")
    }

    private func catalog(_ service: StreamingService) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !service.universes.isEmpty { universes(service) }
                Button { browser.open(.franchises) } label: {
                    Label("All Watch Orders", systemImage: "list.number")
                }
                if !service.collections.isEmpty {
                    if let visit = lastVisit, service.collections.contains(where: { $0.1.contains(visit.guideID) }) {
                        returnCard(visit)
                    }
                    ServiceGuideGroups(service: service, guides: browser.franchises, select: { browser.open(.guide($0)) },
                                       art: { browser.guideArt[$0.id] },
                                       loadArt: browser.tmdb == nil ? nil : { await browser.loadGuideArt($0) })
                    CatalogStatus(browser: browser, section: .franchises, empty: browser.franchises.isEmpty, message: "No guides listed.")
                }
                ViewThatFits(in: .horizontal) {
                    HStack { listingsHeading.fixedSize(); Spacer(); filters(service).fixedSize() }
                    VStack(alignment: .leading) { listingsHeading; filters(service) }
                }
                if let studio = browser.studio {
                    Button { browser.studio = nil } label: {
                        Label(studio.name, systemImage: "xmark.circle.fill")
                    }
                    .accessibilityLabel("Remove \(studio.name) filter")
                }
                titleGrid(empty: "No listings for this selection.")
            }
            .padding(.bottom, 88)
        }
        .scrollPosition(id: $browser.titleAnchor)
    }

    @ViewBuilder private func titleGrid(empty: String) -> some View {
        let width: CGFloat = size.isAccessibilitySize ? 230 : 166
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width + 4), spacing: 16, alignment: .top)], spacing: 22) {
            ForEach(browser.titles) { item in
                posterButton(item, width: width)
                    .limitArtworkDemandToScrollViewport()
            }
        }
        .scrollTargetLayout()
        CatalogStatus(browser: browser, section: .titles, empty: browser.titles.isEmpty, message: empty)
        if browser.nextPage != nil && !browser.loading.contains(.titles) && !browser.failures.contains(.titles) {
            Button("Show More") { Task { await browser.load(.titles, more: true) } }
                .frame(maxWidth: .infinity)
        }
    }

    /// The service's universes as banner cards, Disney+ style.
    private func universes(_ service: StreamingService) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Universes").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 420 : 300), spacing: 18, alignment: .top)],
                      spacing: 18) {
                ForEach(service.universes) { universe in
                    UniverseCard(universe: universe, showcase: browser.showcases[universe.id]) {
                        browser.open(.universe(service, universe))
                    }
                }
            }
            if browser.loading.contains(.universes) || browser.failures.contains(.universes) {
                CatalogStatus(browser: browser, section: .universes, empty: browser.showcases.isEmpty, message: "")
            }
        }
    }

    /// One universe, Disney+ style: a hero banner, its watch orders as
    /// banners, artwork rows, then every listed title with the filters.
    private func hub(_ universe: ServiceUniverse, in service: StreamingService) -> some View {
        let byID = Dictionary(browser.franchises.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let guides = universe.guides.compactMap { byID[$0] }
        let rows: [(UniverseShelf, [MediaPreview])] = UniverseShelf.rows(for: service).compactMap { row in
            guard let items = browser.shelves[row.id], !items.isEmpty else { return nil }
            return (row, items)
        }
        let hero = browser.showcases[universe.id] ?? rows.first?.1.first { $0.backdropURL != nil }
        return ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                UniverseHero(universe: universe, service: service.name, showcase: hero)
                if !guides.isEmpty {
                    shelf("Watch Orders") {
                        ForEach(guides) { guide in
                            GuideBanner(guide: guide, art: browser.guideArt[guide.id],
                                        load: { await browser.loadGuideArt(guide) }) { browser.open(.guide(guide)) }
                        }
                    }
                }
                ForEach(rows, id: \.0.id) { row, items in
                    shelf(row.title) {
                        ForEach(items.prefix(20)) { item in posterButton(item, width: size.isAccessibilitySize ? 200 : 150) }
                    }
                }
                if browser.loading.contains(.shelves) || browser.failures.contains(.shelves) {
                    CatalogStatus(browser: browser, section: .shelves, empty: rows.isEmpty, message: "")
                }
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack { allTitlesHeading.fixedSize(); Spacer(); formatAndSort(service).fixedSize() }
                        VStack(alignment: .leading) { allTitlesHeading; formatAndSort(service) }
                    }
                    titleGrid(empty: "No \(universe.name) titles listed on \(service.name) in \(browser.region.title) for this selection.")
                }
            }
            .padding(.bottom, 88)
        }
        .scrollPosition(id: $browser.titleAnchor)
    }

    private var allTitlesHeading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("All Titles").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("In \(browser.region.title) · JustWatch via TMDB").font(.footnote).foregroundStyle(VPColor.textSecondary)
        }
    }

    /// A titled row of artwork. Accessibility sizes stack it instead of scrolling sideways.
    @ViewBuilder private func shelf<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 14) { content() }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) { content() }.padding(.vertical, 6)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func posterButton(_ item: MediaPreview, width: CGFloat) -> some View {
        let details = { _ = showDetail(DiscoverNavigationPolicy.browseRoute(for: item)) }
        return Button(action: details) {
            MediaCardView(item: item, posterWidth: width)
        }
        .buttonStyle(.plain)
        .contentShape(.interaction, Rectangle())
        .accessibilityHint("Show title details.")
        .posterHoldMenu(for: item, allowsLibrary: true, moreInfo: details)
    }

    private var listingsHeading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("In \(browser.region.title)").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("JustWatch via TMDB").font(.footnote).foregroundStyle(VPColor.textSecondary)
        }
    }

    @ViewBuilder private func filters(_ service: StreamingService) -> some View {
        Button { showStudios = true } label: { Label("Studio", systemImage: "building.2") }
        formatAndSort(service)
    }

    @ViewBuilder private func formatAndSort(_ service: StreamingService) -> some View {
        VPPicker("Format", selection: $browser.mediaType) {
            if !service.movies.isEmpty { Text("Movies").tag(MediaType.movie) }
            if !service.series.isEmpty { Text("TV Shows").tag(MediaType.series) }
        }.pickerStyle(.menu)
        VPPicker("Sort", selection: $browser.sort) {
            ForEach(ServiceTitleSort.allCases) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.menu)
    }

    private struct TimelineScope: Hashable {
        let storyID: String?
        let continuity: String?
        let length: FranchiseTimeline.Length

        @MainActor init(_ browser: ServiceBrowser) {
            storyID = browser.storyID
            continuity = browser.continuity
            length = browser.plan.length
        }
    }

    private func timeline(_ guide: FranchiseGuide) -> some View {
        let story = browser.story
        let revision = browser.timeline?.revision
        let scope = TimelineScope(browser)
        return VStack(alignment: .leading, spacing: 14) {
            if story == nil, let art = browser.guideArt[guide.id], !size.isAccessibilitySize {
                CatalogBackdropArtwork(url: art, maximumPixelSize: 1_536, requestsEnabled: true) { image in
                    if let image { image.resizable().scaledToFill() } else { Color(red: 0.038, green: 0.051, blue: 0.10) }
                }
                .frame(maxWidth: .infinity).frame(height: 150).clipShape(.rect(cornerRadius: VPRadius.card))
                .overlay { LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom).clipShape(.rect(cornerRadius: VPRadius.card)) }
                .accessibilityHidden(true)
            }
            if story == nil { FranchiseOrderBar(guide: guide, browser: browser) }
            timelineRows(story: story)
                .scrollPosition(id: Binding(
                    get: { story == nil ? browser.timelineAnchor : browser.storyAnchor },
                    set: { position in
                        guard browser.timeline?.revision == revision, TimelineScope(browser) == scope else { return }
                        if story == nil { browser.timelineAnchor = position }
                        else { browser.storyAnchor = position }
                    }
                ), anchor: .top)
                .id(scope)
        }
    }

    private func timelineRows(story: FranchiseStory?) -> some View {
        let rows = browser.plan.rows
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let story {
                    FranchiseStoryHeading(story: story)
                } else {
                    if browser.storyUnavailable {
                        Text("That path is no longer listed. Showing the full watch order.")
                    } else if browser.returnUnavailable {
                        Text("That step has changed. Showing the full watch order.")
                    } else if browser.locationUnavailable {
                        Text("That title isn’t in this selection. Use Find to search the full order.")
                    }
                    if let timeline = browser.timeline {
                        FranchiseLengthControl(plan: browser.plan) { length in
                            browser.chooseLength(length, revision: timeline.revision)
                        }
                    }
                    if let stories = browser.timeline?.stories, !stories.isEmpty {
                        FranchiseStoryShelf(stories: stories) { browser.selectStory($0) }
                    }
                }
                Text("Guide by Watch Order · Includes titles beyond regional listings")
                    .font(.subheadline).foregroundStyle(VPColor.textSecondary)
                CatalogStatus(browser: browser, section: .order, empty: story == nil && rows.isEmpty, message: "No titles in this order.")
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let story {
                        ForEach(Array(story.steps.enumerated()), id: \.element.id) { number, row in
                            step(row, number: number + 1)
                        }
                        if !story.destination.isEmpty {
                            Text("Then Watch").font(.title3.bold()).padding(.vertical, 12)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(story.destination) { row in step(row, number: nil) }
                        }
                    } else {
                        ForEach(rows) { row in step(row, number: row.position) }
                    }
                }.scrollTargetLayout()
            }.padding(.bottom, 88)
        }
    }

    private func step(_ row: FranchiseTimeline.Entry, number: Int?) -> some View {
        GuideStep(item: row, opening: browser.opening?.id == row.id, failed: browser.failedEntry == row.id,
                  number: number, isDestination: number == nil,
                  lastOpened: browser.returnedPosition == row.position && lastVisit != nil,
                  located: browser.storyID == nil && browser.locatedPosition == row.position,
                  showImportance: browser.storyID == nil && browser.plan.length != .essentials) {
            browser.opening = row
        }
    }
}

private struct CatalogStudioPicker: View {
    let service: StreamingService
    let tmdb: TMDBService
    @Binding var selection: CatalogStudio?
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var lookup: String?
    @State private var attempt = 0
    @State private var matches: [CatalogStudio]?
    @State private var failed = false

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Studio or production company", text: $search, prompt: .fieldPrompt("Studio or production company"))
                            .submitLabel(.search)
                            .onSubmit { submit(query) }
                            .onChange(of: query) {
                                if query != lookup { lookup = nil }
                            }
                        Button { submit(query) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.borderless).accessibilityLabel("Search studios")
                            .disabled(!CatalogText.valid(query) || lookup == query)
                    }
                    if selection != nil {
                        Button("Show all studios") { choose(nil) }
                    }
                } footer: {
                    Text("Choose a production credit to narrow \(service.name)’s listings. Watch orders are separate.")
                }

                if let lookup {
                    Section("Results for \(lookup)") {
                        if failed {
                            Button("Couldn’t load studios. Try Again") { submit(lookup) }
                        } else if let matches {
                            if matches.isEmpty { Text("No match. Try a shorter studio name.") }
                            ForEach(matches) { studio in
                                Button { choose(studio) } label: {
                                    HStack {
                                        Text(studio.label)
                                        Spacer()
                                        if selection?.id == studio.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } else {
                            ProgressView().accessibilityLabel("Searching studios")
                        }
                    }
                } else if !service.suggestedStudios.isEmpty {
                    Section("Suggested searches") {
                        ForEach(service.suggestedStudios, id: \.self) { name in
                            Button { submit(name) } label: { Label(name, systemImage: "magnifyingglass") }
                        }
                    }
                }
            }
            .navigationTitle("Filter by Studio")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { VPDismissButton("Cancel").buttonStyle(VPBarButtonStyle(isText: true)) }
            }
        }
        .task(id: "\(attempt)-\(lookup ?? "")") {
            guard let lookup else { return }
            await searchStudios(lookup)
        }
    }

    private func submit(_ text: String) {
        guard CatalogText.valid(text) else { return }
        guard lookup != text || failed else { return }
        attempt &+= 1
        search = text
        matches = nil
        failed = false
        lookup = text
    }

    private func searchStudios(_ text: String) async {
        failed = false
        do {
            let results = try await tmdb.studios(matching: text)
            guard lookup == text, !Task.isCancelled else { return }
            matches = results
        } catch {
            if lookup == text && !Task.isCancelled { failed = true }
        }
    }

    private func choose(_ studio: CatalogStudio?) {
        selection = studio
        dismiss()
    }
}

struct GuideStep: View {
    enum Jump { case withinPlan, fullOrder }

    let item: FranchiseTimeline.Entry
    let opening: Bool
    let failed: Bool
    var number: Int?
    var isDestination = false
    var lastOpened = false
    var located = false
    var showImportance = true
    var jump: Jump?
    let select: () -> Void

    private var detail: String {
        var parts = [item.year, item.kind.capitalized].compactMap { $0 }
        if let season = item.season {
            let label = season == 0 ? "Specials" : "Season \(season)"
            if !item.title.localizedStandardContains(label) { parts.append(label) }
        }
        if showImportance, let importance = item.importance, importance == .essential || importance == .recommended {
            parts.append(importance.rawValue.capitalized)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button(action: select) {
            HStack(spacing: 18) {
                Group {
                    if isDestination {
                        Image(systemName: "flag.checkered").accessibilityLabel("Then watch")
                    } else {
                        Text(String(format: "%02ld", number ?? item.position))
                    }
                }
                .font(.title3.weight(.medium).monospacedDigit()).foregroundStyle(VPColor.accentLight)
                .frame(minWidth: 42)
                VStack(alignment: .leading, spacing: 4) {
                    if lastOpened {
                        Label("Last opened", systemImage: "bookmark.fill")
                            .font(.subheadline.bold()).foregroundStyle(VPColor.accentLight)
                    } else if located {
                        Label("You’re here", systemImage: "arrow.turn.down.right")
                            .font(.subheadline.bold()).foregroundStyle(VPColor.accentLight)
                    }
                    Text(item.title).font(.headline)
                    Text(detail)
                        .font(.subheadline).foregroundStyle(VPColor.textSecondary)
                    if jump == .fullOrder {
                        Text("Show in full order").font(.callout.weight(.medium)).foregroundStyle(VPColor.accentLight)
                    }
                    if failed { Text("Couldn’t open this title. Try again.").font(.footnote) }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if opening {
                    ProgressView()
                } else {
                    Image(systemName: jump == nil ? "chevron.forward" : "arrow.turn.down.right")
                        .foregroundStyle(VPColor.textSecondary).accessibilityHidden(true)
                }
            }
            .padding(.vertical, 14).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 72)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(opening)
        .accessibilityHint(jump == nil ? "Open title details in VPStudio." :
            (jump == .fullOrder ? "Clear filters and jump to this title." : "Jump to this title in the watch order."))
        .background {
            if lastOpened || located { RoundedRectangle(cornerRadius: VPRadius.card).fill(VPColor.accentLight.opacity(0.12)) }
        }
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct ServiceGuideGroups: View {
    let service: StreamingService
    let guides: [FranchiseGuide]
    let select: (FranchiseGuide) -> Void
    /// With TMDB, every watch order is an artwork banner rather than a chip.
    var art: (FranchiseGuide) -> URL? = { _ in nil }
    var loadArt: ((FranchiseGuide) async -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: guides.map { ($0.id, $0) })
        let shownAbove = Set(service.universes.flatMap(\.guides))
        VStack(alignment: .leading, spacing: 16) {
            ForEach(service.collections, id: \.0) { division, ids in
                let matches = ids.compactMap { byID[$0] }
                if Self.showsDivision(matches.map(\.id), shownByUniverses: shownAbove) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(division).font(loadArt == nil ? .headline : .title2.bold())
                            .foregroundStyle(loadArt == nil ? VPColor.textSecondary : VPColor.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        if size.isAccessibilitySize {
                            ForEach(matches) { item($0) }
                        } else {
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: loadArt == nil ? 10 : 16) { ForEach(matches) { item($0) } }
                                    .padding(.vertical, loadArt == nil ? 0 : 6)
                            }.scrollIndicators(.hidden)
                        }
                    }
                }
            }
            if !guides.isEmpty {
                Text("Related watch orders · Not limited to this service").font(.footnote).foregroundStyle(VPColor.textSecondary)
            }
        }
    }

    /// A studio's row is left out when its only watch order is a universe already shown
    /// above (Disney+: "Marvel Studios" held just the Marvel card again; journey J26).
    static func showsDivision(_ guideIDs: [String], shownByUniverses: Set<String>) -> Bool {
        guard !guideIDs.isEmpty else { return false }
        return !(guideIDs.count == 1 && shownByUniverses.contains(guideIDs[0]))
    }

    @ViewBuilder private func item(_ guide: FranchiseGuide) -> some View {
        if let loadArt {
            GuideBanner(guide: guide, art: art(guide), load: { await loadArt(guide) }) { select(guide) }
        } else {
            chip(guide)
        }
    }

    private func chip(_ guide: FranchiseGuide) -> some View {
        Button { select(guide) } label: {
            Text(guide.name).font(.headline)
                .padding(.horizontal, 18).padding(.vertical, 14)
                .frame(minHeight: VPSpace.minTapTarget)
                .background(VPColor.neutral.opacity(0.12), in: VPPillShape())
                .contentShape(VPPillShape())
        }.buttonStyle(.plain).vpInteractive().accessibilityHint("Browse watch orders for \(guide.name).")
    }
}

/// The top of a universe page: its flagship backdrop, name and source.
struct UniverseHero: View {
    let universe: ServiceUniverse
    let service: String
    let showcase: MediaPreview?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            picture
                .frame(maxWidth: .infinity)
                .frame(height: size.isAccessibilitySize ? 220 : 340)
                .overlay {
                    if !size.isAccessibilitySize {
                        LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.9), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                }
                .overlay(alignment: .bottomLeading) { if !size.isAccessibilitySize { caption } }
            if size.isAccessibilitySize {
                caption.frame(maxWidth: .infinity, alignment: .leading).background(Color(red: 0.038, green: 0.051, blue: 0.10))
            }
        }
        .clipShape(.rect(cornerRadius: VPRadius.surface))
        .overlay(RoundedRectangle(cornerRadius: VPRadius.surface, style: .continuous).strokeBorder(.white.opacity(0.14)))
        .accessibilityElement(children: .combine)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(universe.name).font(.largeTitle.weight(.heavy)).lineLimit(size.isAccessibilitySize ? nil : 2)
            Text("\(universe.credit) · \(service)").font(.title3.weight(.medium)).opacity(0.85)
            if let showcase { Text("Featuring \(showcase.title)").font(.callout).opacity(0.75) }
        }
        .foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
        .padding(28)
    }

    private var picture: some View {
        Color(red: 0.038, green: 0.051, blue: 0.10)
            .overlay {
                if let url = showcase?.backdropURL ?? showcase?.posterURL {
                    CatalogBackdropArtwork(url: url, maximumPixelSize: SecureArtworkImagePolicy.featuredBackdropDimension,
                                           requestsEnabled: true) { image in
                        if let image { image.resizable().scaledToFill() }
                    }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

/// A watch order as a banner: its TMDB collection backdrop under the name.
struct GuideBanner: View {
    let guide: FranchiseGuide
    let art: URL?
    var width: CGFloat? = 280
    var load: (() async -> Void)? = nil
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                picture
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if !size.isAccessibilitySize {
                            LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.88), location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .overlay(alignment: .bottomLeading) { if !size.isAccessibilitySize { caption } }
                if size.isAccessibilitySize {
                    caption.frame(maxWidth: .infinity, alignment: .leading).background(Color(red: 0.038, green: 0.051, blue: 0.10))
                }
            }
            .clipShape(.rect(cornerRadius: VPRadius.card))
            .overlay(RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous).strokeBorder(.white.opacity(0.15)))
            .contentShape(.rect(cornerRadius: VPRadius.card))
        }
        .buttonStyle(.plain)
        .vpInteractive()
        .frame(width: size.isAccessibilitySize ? nil : width)
        .task(id: guide.id) { await load?() }
        .accessibilityLabel(guide.name)
        .accessibilityValue("Watch order")
        .accessibilityHint("Show watch orders for \(guide.name).")
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(guide.name).font(.title3.bold()).lineLimit(size.isAccessibilitySize ? nil : 2)
            Label("Watch order", systemImage: "list.number").font(.footnote.weight(.medium)).opacity(0.8)
        }
        .foregroundStyle(.white).multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
    }

    private var picture: some View {
        Color(red: 0.038, green: 0.051, blue: 0.10)
            .overlay {
                LinearGradient(colors: [VPColor.accentLight.opacity(0.3), .clear], startPoint: .topTrailing, endPoint: .bottomLeading)
            }
            .overlay {
                if let art {
                    CatalogBackdropArtwork(url: art, maximumPixelSize: UniverseCard.artPixels, requestsEnabled: true) { image in
                        if let image { image.resizable().scaledToFill() }
                    }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}
