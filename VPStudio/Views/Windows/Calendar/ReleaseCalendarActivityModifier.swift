import Combine
import SwiftUI

struct ReleaseCalendarActivityModifier: ViewModifier {
    @Environment(\.browsingExperience) private var experience
    let disablesAutomaticTasks: Bool
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var revision = UUID()
    private var playbackSuspended: Bool {
        appState.activePlayerSession != nil || !appState.closingPlayerSessionIDs.isEmpty
    }

    private struct RefreshID: Hashable {
        let active: Bool
        let bootstrapping: Bool
        let playbackSuspended: Bool
        let revision: UUID
        let day: ReleaseCalendarDay
    }

    func body(content: Content) -> some View {
        content
            .task(id: RefreshID(active: scenePhase == .active && experience == .advanced, bootstrapping: appState.isBootstrapping,
                playbackSuspended: playbackSuspended, revision: revision, day: appState.releaseCalendarViewModel.today)) {
                guard experience == .advanced, !disablesAutomaticTasks, !playbackSuspended, !appState.isBootstrapping, scenePhase == .active else { return }
                let settings = appState.settingsManager
                await appState.releaseCalendarActivity.load(
                    read: { try await settings.getString(key: SettingsKeys.releaseCalendarLastSeenAt) },
                    write: { try await settings.setString(key: SettingsKeys.releaseCalendarLastSeenAt, value: $0) })
                // Let initial browsing requests settle before schedule lookups.
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                while !Task.isCancelled {
                    // The day-change notification can be delayed. The regular
                    // badge poll also checks the local date before reading.
                    guard !refreshCalendarClock() else { return }
                    await appState.loadReleaseCalendar(includeMovies: false)
                    guard !Task.isCancelled else { return }
                    updateIndicator()
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
            .onChange(of: appState.releaseCalendarViewModel.badgeRevision) { _, _ in updateIndicator() }
            .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { _ in
                guard !disablesAutomaticTasks else { return }
                appState.releaseCalendarViewModel.cancel()
                revision = UUID()
            }
            .onReceive(NotificationCenter.default.publisher(for: .metadataProviderDidChange)
                .merge(with: NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange))) { _ in
                guard !disablesAutomaticTasks else { return }
                appState.releaseCalendarViewModel.invalidate()
                updateIndicator()
                revision = UUID()
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { refreshCalendarClock() }
                else { stopWork() }
            }
            .onChange(of: playbackSuspended) { _, suspended in
                if suspended { stopWork() }
                else { refreshCalendarClock() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
                .merge(with: NotificationCenter.default.publisher(for: .NSSystemClockDidChange))
                .receive(on: RunLoop.main)) { _ in refreshCalendarClock() }
            .onChange(of: experience) { _, mode in
                if mode == .simple { stopWork() }
            }
            .onDisappear { stopWork() }
    }

    @discardableResult
    private func refreshCalendarClock() -> Bool {
        guard experience == .advanced, !disablesAutomaticTasks, !playbackSuspended, scenePhase == .active else { return false }
        let now = Date()
        let timeZone = TimeZone.current
        let changed = appState.releaseCalendarViewModel.refreshLocalDay(now: now, timeZone: timeZone)
        updateIndicator(now: now, timeZone: timeZone)
        return changed
    }

    private func updateIndicator(now: Date = Date(), timeZone: TimeZone = .current) {
        let model = appState.releaseCalendarViewModel
        appState.releaseCalendarActivity.update(entries: model.badgeEntries, blocked: model.badgeHasError,
            now: now, timeZone: timeZone)
    }

    private func stopWork() {
        guard !disablesAutomaticTasks else { return }
        appState.releaseCalendarViewModel.cancel()
        appState.releaseCalendarActivity.cancelLoading()
    }
}
