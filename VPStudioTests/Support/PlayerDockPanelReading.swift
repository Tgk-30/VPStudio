import SwiftUI
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Reading the player's menus in a mounted player. The dock over the picture draws Tools,
/// Speed, Subtitles and Details as a panel inside the window (PlayerDockPopover.swift), not a
/// presented popover; sheets and the detached dock still present. These read both.
@MainActor
extension SwiftUIViewDiagnosticHost.LiveHost {
    /// Elements in every visible window of the host's scene: the detached dock is an ornament,
    /// which may not sit under the hosting view.
    func sceneElements() -> [NSObject] {
        let windows = rootView.window?.windowScene?.windows.filter { !$0.isHidden } ?? []
        var all = SwiftUIViewDiagnosticHost.elements(rootView)
        for window in windows { all += SwiftUIViewDiagnosticHost.elements(window) }
        var seen = Set<ObjectIdentifier>()
        return all.filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    /// As `sceneElements`, without the windows other tests are showing at the same moment: a
    /// test's own window has a `UIHostingController<AnyView>` at its root (LiveHost), the
    /// system's windows for this one (ornaments) do not. Suites run side by side in one
    /// process, so on run 86 a dock lookup also found a browser's "Start Setup" and another
    /// player's "Try Again".
    func ownSceneElements() -> [NSObject] {
        let own = rootView.window
        let windows = own?.windowScene?.windows.filter { window in
            !window.isHidden && (window === own || !(window.rootViewController is UIHostingController<AnyView>))
        } ?? []
        var all = SwiftUIViewDiagnosticHost.elements(rootView)
        for window in windows { all += SwiftUIViewDiagnosticHost.elements(window) }
        var seen = Set<ObjectIdentifier>()
        return all.filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    /// The open dock panel's frame, from its marker element.
    var dockPanelFrame: CGRect? {
        SwiftUIViewDiagnosticHost.elements(rootView)
            .first { $0.accessibilityLabel == PlayerDockPanelPlacement.accessibilityLabel }?.accessibilityFrame
    }

    /// Elements drawn inside the open dock panel.
    func dockPanelElements() -> [NSObject] {
        guard let panel = dockPanelFrame else { return [] }
        let bounds = panel.insetBy(dx: -1, dy: -1)
        return SwiftUIViewDiagnosticHost.elements(rootView).filter { element in
            element.accessibilityLabel != PlayerDockPanelPlacement.accessibilityLabel
                && bounds.contains(CGPoint(x: element.accessibilityFrame.midX, y: element.accessibilityFrame.midY))
        }
    }

    /// Text in whatever menu is open: a presented one, or the dock panel in the window.
    func menuText() -> [String] {
        presentedText() + dockPanelElements().compactMap { element in
            let label = element.accessibilityLabel ?? ""
            let value = element.accessibilityValue ?? ""
            let text = value.isEmpty ? label : label.isEmpty ? value : "\(label): \(value)"
            return text.isEmpty ? nil : text
        }
    }

    var isMenuOpen: Bool {
        rootView.window?.rootViewController?.presentedViewController != nil || dockPanelFrame != nil
    }

    /// Activates the button labelled exactly `label` in the open menu, presented or in the window.
    @discardableResult
    func activateMenu(_ label: String) -> Bool {
        if activatePresented(label) { return true }
        return dockPanelElements().first {
            $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
        }?.accessibilityActivate() == true
    }

    /// Activates the first button whose label contains `text` in the open menu.
    @discardableResult
    func activateMenu(containing text: String) -> Bool {
        var presented = rootView.window?.rootViewController?.presentedViewController
        while let controller = presented {
            if controller.isViewLoaded, let element = SwiftUIViewDiagnosticHost.elements(controller.view).first(where: {
                ($0.accessibilityLabel ?? "").contains(text) && $0.accessibilityTraits.contains(.button)
            }) { return element.accessibilityActivate() }
            presented = controller.presentedViewController
        }
        return dockPanelElements().first {
            ($0.accessibilityLabel ?? "").contains(text) && $0.accessibilityTraits.contains(.button)
        }?.accessibilityActivate() == true
    }
}
#endif
