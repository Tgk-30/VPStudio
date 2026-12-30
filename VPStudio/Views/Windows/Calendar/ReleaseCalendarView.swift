import SwiftUI

struct ReleaseCalendarView: View {
    @Environment(\.vpLanguage) private var navText
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("calendar_release_filter") private var filterValue = "all"
    @AppStorage("calendar_presentation") private var presentation = "month"
    @AppStorage(VPDesignFlags.useObsidianGlassKey) private var useObsidianGlass = true
    @State private var loadTask: Task<Void, Never>?
    @State private var showsMetadataSettings = false
    /// Once per visit, Month view brings today's week into view (journey J25).
    @State private var opening = ReleaseCalendarOpening()
    #if DEBUG && targetEnvironment(simulator)
    @State private var didOpenQAScheduledEpisode = false
    #endif

    private struct ScheduleRequest: Equatable {
        let isVisible: Bool
        let day: ReleaseCalendarDay
    }

    private var model: ReleaseCalendarViewModel { appState.releaseCalendarViewModel }
    @Environment(\.browserPageIsShown) private var pageIsShown
    private var isCalendarVisible: Bool {
        scenePhase == .active && appState.isShown(.calendar, page: pageIsShown) && appState.calendarDetailSelection == nil
            && !appState.isShowingSetup && !appState.isBootstrapping && appState.activePlayerSession == nil
            && appState.closingPlayerSessionIDs.isEmpty
    }
    private var releaseKind: ReleaseCalendarEntry.Kind? { .init(rawValue: filterValue) }
    private var detailSelection: Binding<MediaPreview?> {
        appState.retainedBrowserDestination(.calendar, \.calendarDetailSelection)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                calendarScroll(width: geometry.size.width) {
                    scroll.scrollTo("calendar.selectedDayPanel", anchor: .top)
                }
                .modifier(ReleaseCalendarOpeningScroll(opening: $opening, viewport: geometry.size.height,
                    shows: ReleaseCalendarTodayReveal(ready: model.updatedAt != nil, presentation: presentation,
                                                      today: model.today, displayed: model.displayedMonth).shows))
            }
        }
        .background {
            if useObsidianGlass { VPBackground(suppressesMaterial: true) }
            else { VPMenuBackground().ignoresSafeArea() }
        }
        .navigationTitle(navText.title(.calendar))
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .opensTitle(detailSelection, appState.openTitle(appState.calendarDetailSelection, at: .calendar))
        .onAppear {
            if !["all", "movie", "episode"].contains(filterValue) { filterValue = "all" }
            if !["month", "agenda"].contains(presentation) { presentation = "month" }
        }
        .onChange(of: ScheduleRequest(isVisible: isCalendarVisible, day: model.today), initial: true) { _, request in
            if request.isVisible { reload() }
            else { loadTask?.cancel() }
        }
        .onChange(of: isCalendarVisible, initial: true) { _, visible in
            if visible { markCalendarSeen() }
        }
        .onDisappear { loadTask?.cancel(); model.cancel() }
        .onChange(of: model.updatedAt) { _, date in
            if date != nil { markCalendarSeen() }
        }
        #if DEBUG && targetEnvironment(simulator)
        .onChange(of: model.badgeRevision) { _, _ in
            guard isCalendarVisible, FunctionalSimulatorQA.isEnabled, !didOpenQAScheduledEpisode,
                  ProcessInfo.processInfo.environment["VPSTUDIO_QA_CALENDAR_OPEN_EPISODE"] == "1",
                  let entry = model.snapshot.entries.first(where: { $0.kind == .episode }) else { return }
            didOpenQAScheduledEpisode = true
            openRelease(entry)
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { _ in reload(force: true) }
        .onReceive(NotificationCenter.default.publisher(for: .metadataProviderDidChange)) { _ in reload(force: true) }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
            appState.calendarDetailSelection = nil
            reload(force: true)
        }
    }

    private func calendarScroll(width: CGFloat, revealSelectedDay: @escaping () -> Void) -> some View {
        let previewLimit = ReleaseCalendarMonthLayout.previewLimit(windowWidth: width,
            accessibility: dynamicTypeSize.isAccessibilitySize)
        let month = model.dayIndex.month(containing: model.displayedMonth, kind: releaseKind)
        return ScrollView {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                header
                if let message = appState.releaseCalendarActivity.errorMessage {
                    HStack(alignment: .top, spacing: 12) {
                        Label(message, systemImage: "exclamationmark.triangle").font(.callout)
                        Spacer(minLength: 8)
                        Button("Retry") { markCalendarSeen() }
                    }
                    .padding(14).glassSurface(.raised)
                }
                if !model.isSupported {
                    VPStateCard(systemImage: "calendar.badge.exclamationmark", title: MetadataSetupCopy.title,
                        message: ReleaseCalendarCopy.needsCatalog,
                        actionTitle: "Connect Catalog", action: { showsMetadataSettings = true })
                        // Centred in the page, not pinned to the leading third (acceptance Turn Y).
                        .frame(maxWidth: .infinity)
                } else {
                    notices
                    filters
                    monthNavigation(month).calendarPlace(\.monthRow, in: $opening)
                    if model.isLoading && model.updatedAt == nil {
                        ProgressView("Loading release dates…").frame(maxWidth: .infinity, minHeight: 220)
                    } else if presentation == "agenda" {
                        agenda(month)
                    } else if previewLimit > 0 {
                        monthGrid(previewLimit: previewLimit, revealSelectedDay: revealSelectedDay)
                        selectedDayPanel.id("calendar.selectedDayPanel")
                    } else if width >= 900 && !dynamicTypeSize.isAccessibilitySize {
                        HStack(alignment: .top, spacing: 24) {
                            monthGrid().frame(maxWidth: .infinity)
                            selectedDayPanel.frame(width: max(280, min(360, width * 0.32)))
                        }
                    } else {
                        monthGrid()
                        selectedDayPanel
                    }
                    coverageNote
                }
            }
            .padding(ReleaseCalendarMonthLayout.pagePadding)
            .frame(maxWidth: ReleaseCalendarMonthLayout.maximumPageWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
            .coordinateSpace(.named(ReleaseCalendarOpening.space))
        }
    }

    private var header: some View {
        headerContent
            .sheet(isPresented: $showsMetadataSettings) {
                MetadataSettingsSheet(doneAccessibilityID: "calendar.metadataSettings.done",
                                      onDone: { showsMetadataSettings = false })
            }
    }

    private var headerContent: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                VPPageHeading(title: navText == .english ? "Release calendar" : navText.title(.calendar), subtitle: ReleaseCalendarCopy.subtitle)
                if model.usesYAWFSource {
                    Label("Schedule from YAWF Stream", systemImage: "server.rack")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("calendar.yawfCatalog")
                }
            }
            Spacer(minLength: 0)
            Button { reload(force: true) } label: {
                Label(model.isLoading ? "Refreshing" : "Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(model.isLoading)
            .accessibilityIdentifier("calendar.refresh")
        }
    }

    @ViewBuilder private var notices: some View {
        if model.pendingSeriesCount > 0 {
            Label("Checked \(model.completedSeriesCount) of \(model.totalSeriesCount) followed shows. \(model.isLoading ? "More dates are loading…" : "Refresh to continue loading dates.")",
                systemImage: "calendar.badge.clock")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let error = model.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(VPColor.status(.orange, light: VPColor.warning)).fixedSize(horizontal: false, vertical: true)
        }
        if model.snapshot.failedLookups > 0 {
            Label("\(ReleaseCalendarPolicy.countLabel(model.snapshot.failedLookups, noun: "schedule lookup")) failed. Some dates may be missing; Refresh to retry.", systemImage: "wifi.exclamationmark")
                .foregroundStyle(VPColor.status(.orange, light: VPColor.warning)).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if model.missingTitleCount > 0 {
            Label("\(ReleaseCalendarPolicy.countLabel(model.missingTitleCount, noun: "saved title")) \(model.missingTitleCount == 1 ? "needs" : "need") metadata. Open in Library to refresh details.", systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var filters: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Release type").font(.headline)
                    Spacer(minLength: 12)
                    typeOptions.pickerStyle(.menu).accessibilityIdentifier("calendar.filter")
                }
                HStack {
                    Text("Calendar view").font(.headline)
                    Spacer(minLength: 12)
                    viewOptions.pickerStyle(.menu).accessibilityIdentifier("calendar.presentation")
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { typePicker; Spacer(minLength: 10); viewPicker }
                VStack(alignment: .leading, spacing: 12) { typePicker; viewPicker }
            }
        }
    }

    private var typeOptions: some View {
        VPPicker("Release type", selection: $filterValue) {
            Text("All").tag("all")
            Text("Episodes").tag("episode")
            Text("Movies").tag("movie")
        }
    }

    private var typePicker: some View {
        // The system control draws white labels in both looks.
        GlassPillPicker(options: ["all", "episode", "movie"], selection: $filterValue) {
            $0 == "all" ? "All" : $0 == "episode" ? "Episodes" : "Movies"
        }
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Release type")
            .accessibilityIdentifier("calendar.filter")
    }

    private var viewOptions: some View {
        VPPicker("Calendar view", selection: $presentation) {
            Text("Month").tag("month")
            Text("Agenda").tag("agenda")
        }
    }

    private var viewPicker: some View {
        GlassPillPicker(options: ["month", "agenda"], selection: $presentation) {
            $0 == "month" ? "Month" : "Agenda"
        }
        .frame(maxWidth: 280)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar view")
            .accessibilityIdentifier("calendar.presentation")
    }

    private func monthNavigation(_ month: ReleaseCalendarDayIndex.Month) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button { model.moveMonth(-1) } label: { Image(systemName: "chevron.backward") }
                    .buttonStyle(VPButtonStyle(kind: .icon))
                    .accessibilityLabel("Previous month").accessibilityIdentifier("calendar.previousMonth")
                Text(model.displayedMonth.label(template: "LLLL yyyy"))
                    .font(.title2.bold()).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                Button("Today") { model.selectToday() }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("calendar.today")
                Button { model.moveMonth(1) } label: { Image(systemName: "chevron.forward") }
                    .buttonStyle(VPButtonStyle(kind: .icon))
                    .accessibilityLabel("Next month").accessibilityIdentifier("calendar.nextMonth")
            }
            Text("\(ReleaseCalendarPolicy.countLabel(month.count)) · \(ReleaseCalendarPolicy.countLabel(month.episodeCount, noun: "episode")) · \(ReleaseCalendarPolicy.countLabel(month.movieCount, noun: "movie"))")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func monthGrid(previewLimit: Int = 0, revealSelectedDay: (() -> Void)? = nil) -> some View {
        let days = ReleaseCalendarPolicy.monthGrid(containing: model.displayedMonth)
        let index = model.dayIndex
        let kind = releaseKind
        return VStack(spacing: ReleaseCalendarMonthLayout.spacing) {
            HStack(spacing: ReleaseCalendarMonthLayout.spacing) {
                ForEach(Array(days.prefix(ReleaseCalendarMonthLayout.columnCount))) { day in
                    Text(day.label(template: "EEEEE")).font(.caption.bold()).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).accessibilityLabel(day.label(template: "EEEE"))
                }
            }
            // A month is at most 42 tiles. Lay it out as real rows so every
            // day in a week is as tall as the busiest one.
            Grid(horizontalSpacing: ReleaseCalendarMonthLayout.spacing, verticalSpacing: ReleaseCalendarMonthLayout.spacing) {
                ForEach(ReleaseCalendarMonthLayout.weeks(days), id: \.first) { week in
                    GridRow {
                        ForEach(week) { day in
                            ReleaseCalendarDayTile(day: day, entries: index.entries(on: day, kind: kind), isSelected: day == model.selectedDay,
                                isToday: day == model.today, isInMonth: day.month == model.displayedMonth.month
                                    && day.year == model.displayedMonth.year, previewLimit: previewLimit,
                                onSelect: {
                                    model.select(day)
                                    opening.isOver = true
                                    revealSelectedDay?()
                                }, onOpen: openRelease)
                                .background {
                                    if day == model.today {
                                        Color.clear.calendarPlace(\.todaysWeek, in: $opening).accessibilityHidden(true)
                                    }
                                }
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(ReleaseCalendarMonthLayout.gridPadding)
        .glassSurface(.rest, cornerRadius: VPRadius.card)
    }

    private var selectedDayPanel: some View {
        let entries = model.dayIndex.entries(on: model.selectedDay, kind: releaseKind)
        return VStack(alignment: .leading, spacing: 14) {
            dateHeading(model.selectedDay)
            Text(ReleaseCalendarPolicy.countLabel(entries.count)).font(.subheadline).foregroundStyle(.secondary)
            if entries.isEmpty { emptyDate } else {
                ForEach(entries) { releaseRow($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(20)
        .glassSurface(.rest, cornerRadius: VPRadius.card)
    }

    private var emptyDate: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(model.snapshot.failedLookups > 0 || model.errorMessage != nil ? "Schedule incomplete" : "Nothing scheduled", systemImage: "calendar")
                .font(.headline)
            Text("Choose a date with a release count, or view the agenda.").font(.callout).foregroundStyle(.secondary)
            if let next = model.dayIndex.nextDate(after: model.selectedDay, kind: releaseKind) {
                Button("Next release: \(next.label(template: "MMM d"))") { model.select(next) }
                    .accessibilityIdentifier("calendar.nextRelease")
            }
        }.padding(.vertical, 16)
    }

    private func agenda(_ month: ReleaseCalendarDayIndex.Month) -> some View {
        let index = model.dayIndex
        let kind = releaseKind
        return LazyVStack(alignment: .leading, spacing: 22) {
            if month.days.isEmpty {
                VPStateCard(systemImage: "calendar", title: model.snapshot.failedLookups > 0 || model.errorMessage != nil ? "Schedule incomplete" : "No scheduled releases this month",
                    message: filterValue == "episode" && model.snapshot.followedSeriesCount == 0
                        ? "Add a series to Watchlist or Favorites to follow its scheduled episodes."
                        : "Try another month or release type. This is the provider's current schedule, not a complete release archive.")
                    .frame(maxWidth: .infinity)
            }
            ForEach(month.days) { day in
                VStack(alignment: .leading, spacing: 12) {
                    dateHeading(day)
                    ForEach(index.entries(on: day, kind: kind)) { releaseRow($0) }
                }
            }
        }
    }

    private func dateHeading(_ day: ReleaseCalendarDay) -> some View {
        let label = day.label(template: "EEEE MMMM d")
        return Text(day == model.today ? "Today · \(label)" : label)
            .font(.title3.bold()).accessibilityAddTraits(.isHeader)
    }

    private func releaseRow(_ entry: ReleaseCalendarEntry) -> some View {
        Button { openRelease(entry) } label: {
            HStack(alignment: .center, spacing: 14) {
                CalendarReleaseArtwork(entry: entry)
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.media.title).font(.headline).lineLimit(2)
                    Text(entry.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    Label(entry.kind == .episode ? "Episode" : "Movie release", systemImage: entry.kind == .episode ? "tv" : "film")
                        .font(.caption).foregroundStyle(entry.kind == .episode ? VPColor.status(.cyan, light: VPColor.info) : VPColor.status(.orange, light: VPColor.warning))
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
            }
            .padding(12).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open title details\(entry.episode.map { ", season \($0.seasonNumber), episode \($0.episodeNumber)" } ?? "")")
        .accessibilityIdentifier("calendar.release.\(entry.id)")
    }

    private var coverageNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("TMDB schedule dates aren't a guarantee of streaming availability; dates can vary by region.")
            if model.usesYAWFSource {
                Text("Movies come from the server's Now Playing and Upcoming lists. Upcoming episode dates are checked for shows in this device's Watchlist and Favorites. Unscheduled or unavailable dates may not be listed.")
            } else {
                Text("Movies come from Now Playing and Upcoming. For followed shows, Calendar checks current and upcoming seasons for scheduled episodes and recent releases from the past 14 days.")
            }
            if model.snapshot.followedSeriesCount == 0 {
                Button("Follow series in Library") { appState.selectedTab = .library }
            }
            if let updated = model.updatedAt { Text("Updated \(updated.formatted(date: .abbreviated, time: .shortened)) · provider responses may be cached") }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func reload(force: Bool = false) {
        guard isCalendarVisible else { return }
        loadTask?.cancel()
        let state = appState
        loadTask = Task { await state.loadReleaseCalendar(force: force) }
    }

    private func openRelease(_ entry: ReleaseCalendarEntry) {
        guard isCalendarVisible, appState.selectedTab == .calendar,
              let preview = model.detailsForRelease(entry.id) else { return }
        appState.calendarDetailSelection = preview
    }

    private func markCalendarSeen() {
        guard isCalendarVisible else { return }
        let activity = appState.releaseCalendarActivity
        let settings = appState.settingsManager
        Task {
            guard isCalendarVisible else { return }
            await activity.markSeen {
                try await settings.setString(key: SettingsKeys.releaseCalendarLastSeenAt, value: $0)
            }
        }
    }
}

enum ReleaseCalendarMonthLayout {
    static let columnCount = 7
    static let spacing: CGFloat = 8
    static let gridPadding: CGFloat = 16
    static let pagePadding: CGFloat = VPSpace.roomy
    static let maximumPageWidth: CGFloat = 1_280
    static let minimumPreviewTileWidth: CGFloat = 140

    static func weeks(_ days: [ReleaseCalendarDay]) -> [[ReleaseCalendarDay]] {
        stride(from: 0, to: days.count, by: columnCount).map { Array(days[$0..<min($0 + columnCount, days.count)]) }
    }

    static func previewLimit(windowWidth: CGFloat, accessibility: Bool) -> Int {
        guard windowWidth.isFinite, !accessibility else { return 0 }
        let usable = min(windowWidth, maximumPageWidth) - 2 * (pagePadding + gridPadding)
            - CGFloat(columnCount - 1) * spacing
        return usable >= CGFloat(columnCount) * minimumPreviewTileWidth ? 2 : 0
    }
}

struct ReleaseCalendarDayTile: View {
    let day: ReleaseCalendarDay
    let entries: [ReleaseCalendarEntry]
    let isSelected: Bool
    let isToday: Bool
    let isInMonth: Bool
    let previewLimit: Int
    let onSelect: () -> Void
    let onOpen: (ReleaseCalendarEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            dateButton
            if previewLimit > 0 {
                ForEach(entries.prefix(previewLimit)) { entry in
                    previewButton(entry)
                }
                if entries.count > previewLimit {
                    Button(action: onSelect) {
                        Text("+\(entries.count - previewLimit) more").font(.caption)
                            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).hoverEffect(.highlight)
                    .accessibilityLabel("Show all \(ReleaseCalendarPolicy.countLabel(entries.count))")
                    .accessibilityIdentifier("calendar.more.\(day.rawValue)")
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isSelected ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                .allowsHitTesting(false)
        }
    }

    private var dateButton: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Text("\(day.day)").font(.body.weight(isToday ? .bold : .regular))
                    if isToday { Image(systemName: "circle.fill").font(.system(size: 5)) }
                    Spacer(minLength: 0)
                    if previewLimit > 0 && !entries.isEmpty {
                        Text("\(entries.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if previewLimit == 0 && !entries.isEmpty {
                    Text("\(entries.count)").font(.caption.bold())
                    HStack(spacing: 3) {
                        if entries.contains(where: { $0.kind == .episode }) { Image(systemName: "tv").foregroundStyle(.cyan) }
                        if entries.contains(where: { $0.kind == .movie }) { Image(systemName: "film").foregroundStyle(VPColor.status(.orange, light: VPColor.warning)) }
                    }.font(.caption2)
                }
            }
            // Titles below the date are targets of their own, so the date
            // can sit closer to them without shrinking an empty day.
            .frame(maxWidth: .infinity, minHeight: previewLimit > 0 && !entries.isEmpty ? 44 : VPSpace.minTapTarget,
                   alignment: .topLeading)
            .contentShape(Rectangle())
            .foregroundStyle(isInMonth ? .primary : .secondary)
        }
        .buttonStyle(.plain)
        // Keep this a button for VoiceOver: ignoring its children removes the action.
        .accessibilityLabel("\(day.label(template: "EEEE MMMM d yyyy")), \(ReleaseCalendarPolicy.countLabel(entries.count))\(isToday ? ", Today" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Show releases scheduled on this date")
        .accessibilityIdentifier("calendar.day.\(day.rawValue)")
        .measuredHighlight()
    }

    private func previewButton(_ entry: ReleaseCalendarEntry) -> some View {
        let tint = entry.kind == .episode ? VPColor.status(.cyan, light: VPColor.info) : VPColor.status(.orange, light: VPColor.warning)
        return Button { onOpen(entry) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.media.title).font(.caption.weight(.semibold)).lineLimit(2)
                Label(entry.episode.map { "S\($0.seasonNumber) · E\($0.episodeNumber)" } ?? "Movie",
                      systemImage: entry.kind == .episode ? "tv" : "film")
                    .font(.caption2).foregroundStyle(tint).lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("\(entry.media.title), \(entry.detail)")
        .accessibilityHint("Open title details")
        .accessibilityIdentifier("calendar.preview.\(entry.id)")
    }
}

struct CalendarReleaseArtwork: View {
    let entry: ReleaseCalendarEntry
    @State private var attempt = 0
    private var candidates: [URL] {
        let urls = entry.kind == .episode
            ? [entry.episode?.stillURL, entry.media.backdropURL, entry.media.posterURL]
            : [entry.media.posterURL, entry.media.backdropURL]
        var seen = Set<URL>()
        return urls.compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        let urls = candidates
        let url = urls.indices.contains(attempt) ? urls[attempt] : nil
        return SecureAsyncArtworkImage(url: url, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize) { phase in
            switch phase {
            case .success(let image): image.resizable().scaledToFill()
            case .failure:
                fallback.task(id: url) {
                    guard !Task.isCancelled, urls.indices.contains(attempt + 1), candidates == urls else { return }
                    attempt += 1
                }
            default: fallback
            }
        }
        .id(url)
        .frame(width: entry.kind == .episode ? 88 : 50, height: entry.kind == .episode ? 58 : 76)
        .clipped().clipShape(RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous))
        .onChange(of: urls) { _, _ in attempt = 0 }
        // A long agenda realizes rows ahead of the viewport: only those on
        // screen fetch their poster (E6).
        .limitArtworkDemandToScrollViewport()
        .accessibilityHidden(true)
    }

    private var fallback: some View {
        Image(systemName: entry.kind == .episode ? "tv" : "film").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One name for the missing thing in sentences (journey J4, J12).
/// Month view, this month, loaded: bring today's week into view once per visit.
struct ReleaseCalendarTodayReveal: Equatable {
    let ready: Bool
    let presentation: String
    let today: ReleaseCalendarDay
    let displayed: ReleaseCalendarDay

    var shows: Bool {
        ready && presentation == "month" && today.year == displayed.year && today.month == displayed.month
    }
}

enum ReleaseCalendarCopy {
    /// What is listed: every release this month, and episodes of followed shows (journey J25).
    static let subtitle = "Releases this month, and episodes of shows you follow"
    static let needsCatalog = "Add a TMDB key in Settings → Movie & TV Metadata, or connect a YAWF Stream server with release dates, to see this calendar. OMDb alone does not provide release dates."
}
