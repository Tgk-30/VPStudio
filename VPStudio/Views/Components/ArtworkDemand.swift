import SwiftUI
import os

private enum ArtworkDemandSuspendedKey: EnvironmentKey {
    static let defaultValue = false
}

private enum ArtworkViewportVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var artworkDemandSuspended: Bool {
        get { self[ArtworkDemandSuspendedKey.self] }
        set { self[ArtworkDemandSuspendedKey.self] = newValue }
    }

    var artworkViewportVisible: Bool {
        get { self[ArtworkViewportVisibleKey.self] }
        set { self[ArtworkViewportVisibleKey.self] = newValue }
    }
}

private struct ArtworkDemandTask<ID: Hashable & Sendable>: ViewModifier {
    private struct TaskIdentity: Hashable {
        let resource: ID
        let allowsDemand: Bool
    }

    @Environment(\.artworkDemandSuspended) private var suspended
    @Environment(\.artworkViewportVisible) private var viewportVisible
    let id: ID
    let load: @MainActor () async -> Void

    func body(content: Content) -> some View {
        let identity = TaskIdentity(resource: id, allowsDemand: !suspended && viewportVisible)
        // Visibility and a covered browser control the task, not card
        // identity. Warm artwork can still paint without a task.
        content.task(id: identity) {
            guard identity.allowsDemand, !Task.isCancelled else { return }
            await load()
        }
    }
}

private struct ArtworkViewportDemand: ViewModifier {
    @Environment(\.artworkViewportVisible) private var enclosingViewportVisible
    @State private var isVisible = false
    /// Bumped after the card has appeared and had a layout pass, so the
    /// geometry callback below reports at least once with real scroll bounds
    /// even when nothing moves afterwards (rows inserted into a settled page).
    @State private var settle = 0
    @State private var reportedSettle = 0

    func body(content: Content) -> some View {
        content
            // A poster can be visible in its horizontal rail while the
            // entire rail is outside the vertical Home viewport.
            .environment(\.artworkViewportVisible, enclosingViewportVisible && isVisible)
            // Begin at the leading edge of the viewport. Lazy collection
            // realization alone can happen several rows ahead of the viewer.
            .onScrollVisibilityChange(threshold: ArtworkViewportVisibility.threshold) {
                set($0, via: "scroll", measure: nil)
            }
            // A card inserted already on screen (an episode rail whose rows
            // arrive after the page is shown) gets no scroll callback, and
            // onGeometryChange reports only later changes. Measure once when
            // the card appears, then on every geometry change. A card realized
            // off screen still measures as not visible and doesn't load ahead.
            .onGeometryChange(for: SettledMeasure.self) { proxy in
                SettledMeasure(measure: ArtworkViewportVisibility.Measure(proxy), settle: settle)
            } action: { probe in
                let settled = probe.settle != reportedSettle
                reportedSettle = probe.settle
                if settled { ArtworkQALog.probe(via: "settle\(probe.settle)", measure: probe.measure) }
                set(probe.measure.isVisible, via: settled ? "settle" : "geometry", measure: probe.measure)
            }
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear {
                        let measure = ArtworkViewportVisibility.Measure(proxy)
                        ArtworkQALog.probe(via: "appear", measure: measure)
                        set(measure.isVisible, via: "appear", measure: measure)
                    }
                }
            }
            .task {
                // One pass after a main-actor yield, one a moment later: each
                // changes the measured value, so its action runs with the
                // layout as it now is.
                await Task.yield()
                settle = 1
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                settle = 2
            }
    }

    private struct SettledMeasure: Equatable {
        let measure: ArtworkViewportVisibility.Measure
        let settle: Int
    }

    private func set(_ visible: Bool, via source: String, measure: ArtworkViewportVisibility.Measure?) {
        guard visible != isVisible else { return }
        isVisible = visible
        ArtworkQALog.gate(visible, via: source, measure: measure)
    }
}

enum ArtworkViewportVisibility {
    static let threshold = 0.10

    /// The visible share of a card in its nearest horizontal scroll view (its
    /// rail) and its nearest vertical one (the page). A missing scroll view is
    /// no constraint; with neither, the card is not in a scroll view at all.
    struct Measure: Equatable, Sendable {
        var rail: Double?
        var page: Double?

        init(rail: Double?, page: Double?) {
            self.rail = rail
            self.page = page
        }

        /// Each bound is widened by one card length along its own axis: the
        /// page's bound stops above a bottom inset the page still draws under
        /// (the tab ornament), and a card resting there is on screen. The
        /// look-ahead also loads a picture just before it scrolls in; a rail
        /// far below the page or cards well past a rail's edge still wait.
        init(size: CGSize, rail: CGRect?, page: CGRect?) {
            self.init(rail: ArtworkViewportVisibility.fraction(size: size, viewport: rail?.insetBy(dx: -size.width, dy: 0)),
                      page: ArtworkViewportVisibility.fraction(size: size, viewport: page?.insetBy(dx: 0, dy: -size.height)))
        }

        init(_ proxy: GeometryProxy) {
            self.init(size: proxy.size, rail: proxy.bounds(of: .scrollView(axis: .horizontal)),
                      page: proxy.bounds(of: .scrollView(axis: .vertical)))
        }

        var isVisible: Bool {
            let present = [rail, page].compactMap { $0 }
            return !present.isEmpty && present.allSatisfy { $0 >= ArtworkViewportVisibility.threshold }
        }
    }

    /// The share (0...1) of the card inside `viewport`, nil with no viewport.
    static func fraction(size: CGSize, viewport: CGRect?) -> Double? {
        guard let viewport else { return nil }
        guard size.width > 0, size.height > 0 else { return 0 }
        let visible = CGRect(origin: .zero, size: size).intersection(viewport)
        guard !visible.isNull else { return 0 }
        return (visible.width * visible.height) / (size.width * size.height)
    }

    /// Visible within every enclosing scroll view that exists (horizontal
    /// rail, vertical page), and inside at least one.
    static func isVisible(size: CGSize, viewports: [CGRect?]) -> Bool {
        let present = viewports.compactMap { $0 }
        return !present.isEmpty && present.allSatisfy { isVisible(size: size, viewport: $0) }
    }

    /// At least `threshold` of the card's area lies inside the scroll
    /// view's visible bounds (both in the card's own coordinates).
    static func isVisible(size: CGSize, viewport: CGRect?) -> Bool {
        guard let viewport, size.width > 0, size.height > 0 else { return false }
        let visible = CGRect(origin: .zero, size: size).intersection(viewport)
        guard !visible.isNull else { return false }
        return visible.width * visible.height >= threshold * size.width * size.height
    }
}

/// QA-only trace of artwork demand and loads (category qa.artwork). Active only
/// when a VPSTUDIO_QA_* variable is set; asset names and sizes, never a query.
enum ArtworkQALog {
    private static let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "qa.artwork")

    static func gate(_ on: Bool, via source: String, measure: ArtworkViewportVisibility.Measure?) {
        guard QARuntimeOptions.isEnabled else { return }
        func share(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "none" }
        logger.info("QA-ARTWORK gate \(on ? "on" : "off", privacy: .public) via=\(source, privacy: .public) rail=\(share(measure?.rail), privacy: .public) page=\(share(measure?.page), privacy: .public)")
    }

    /// A measure taken when a card appears or settles, logged even when it
    /// doesn't change the gate, so a missing scroll bound shows up.
    static func probe(via source: String, measure: ArtworkViewportVisibility.Measure) {
        guard QARuntimeOptions.isEnabled else { return }
        func share(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "nil" }
        logger.info("QA-ARTWORK probe via=\(source, privacy: .public) visible=\(measure.isVisible, privacy: .public) rail=\(share(measure.rail), privacy: .public) page=\(share(measure.page), privacy: .public)")
    }

    static func request(_ event: String, url: URL?, pixels: Int, detail: String = "") {
        guard QARuntimeOptions.isEnabled else { return }
        let asset = url?.lastPathComponent ?? "none"
        logger.info("QA-ARTWORK request \(event, privacy: .public) asset=\(asset, privacy: .public) px=\(pixels, privacy: .public) \(detail, privacy: .public)")
    }
}

extension View {
    func artworkTask<ID: Hashable & Sendable>(id: ID, load: @escaping @MainActor () async -> Void) -> some View {
        modifier(ArtworkDemandTask(id: id, load: load))
    }

    func limitArtworkDemandToScrollViewport() -> some View {
        modifier(ArtworkViewportDemand())
    }
}
