import SwiftUI
import Darwin

#if os(macOS)
import AppKit
#endif

#if os(visionOS)
import UIKit

/// Shared by live SwiftUI hosts and the video fixtures. connectedScenes
/// is a Set; its first window may be a hidden or parked diagnostic host.
@MainActor
enum VisibleTestWindow {
    private static var scenes: [UIWindowScene] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }
            .sorted { $0.session.persistentIdentifier < $1.session.persistentIdentifier }
    }

    static func preferred(in windows: [UIWindow]) -> UIWindow? {
        let candidates = windows.filter { window in
            guard let scene = window.windowScene, scene.activationState == .foregroundActive,
                  scene.session.role == .windowApplication, window.windowLevel == .normal,
                  !window.isHidden, window.alpha > 0.01,
                  window.rootViewController?.viewIfLoaded?.window === window else { return false }
            // The retained 1×1 hosts have nonempty bounds but no onscreen area.
            let visible = window.frame.intersection(scene.effectiveGeometry.coordinateSpace.bounds)
            return visible.width >= 320 && visible.height >= 180
        }
        return candidates.first(where: \.isKeyWindow) ?? candidates.first
    }

    static var current: UIWindow? { preferred(in: scenes.flatMap(\.windows)) }

    // A host creating its own window needs a scene even before the app
    // window is attached. Never choose a background or immersive scene.
    static var scene: UIWindowScene? { current?.windowScene ?? scenes.first }

    static func describe(_ window: UIWindow) -> String {
        let scene = window.windowScene
        return "scene=\(scene?.session.persistentIdentifier ?? "none") active=\(scene?.activationState == .foregroundActive) "
            + "frame=\(window.frame) key=\(window.isKeyWindow) hidden=\(window.isHidden) level=\(window.windowLevel.rawValue)"
    }

    static var inventory: String {
        let windows = scenes.flatMap(\.windows)
        return windows.isEmpty ? "no foreground application windows" : windows.map(describe).joined(separator: "; ")
    }
}
#endif

@MainActor
enum SwiftUIViewDiagnosticHost {
    /// Polls `condition` every 25 ms until it holds or `timeout` passes, and
    /// says which. Use instead of a fixed sleep whenever an assertion depends
    /// on something the page does after a tap or a load.
    @discardableResult
    static func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                #if os(visionOS)
                print("[UI host timeout] \(VisibleTestWindow.inventory)")
                #endif
                return false
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    #if os(macOS)
    enum SnapshotError: LocalizedError {
        case invalidCanvas(width: CGFloat, height: CGFloat, scale: CGFloat)
        case bitmapAllocationFailed(width: Int, height: Int)
        case pngEncodingFailed

        var errorDescription: String? {
            switch self {
            case let .invalidCanvas(width, height, scale):
                return "Snapshot canvas must use finite positive dimensions and scale (width: \(width), height: \(height), scale: \(scale))."
            case let .bitmapAllocationFailed(width, height):
                return "Could not allocate the \(width)x\(height) snapshot bitmap."
            case .pngEncodingFailed:
                return "AppKit could not encode the rendered snapshot as PNG."
            }
        }
    }
    #endif

    static func render<Content: View>(
        _ view: Content,
        width: CGFloat = 640,
        height: CGFloat = 480
    ) {
        #if os(visionOS)
        if let scene = VisibleTestWindow.scene {
            let host = UIHostingController(rootView: AnyView(view))
            host.view.backgroundColor = .clear

            let window = UIWindow(windowScene: scene)
            window.rootViewController = host
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            window.makeKeyAndVisible()

            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))

            window.isUserInteractionEnabled = false
            window.resignKey()
            window.frame = CGRect(x: -10_000, y: -10_000, width: 1, height: 1)
            retainedWindows.append(window)
            if retainedWindows.count > 8 {
                retainedWindows.removeFirst(retainedWindows.count - 8)
            }
        } else {
            let host = UIHostingController(rootView: AnyView(view))
            host.loadViewIfNeeded()
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
        #elseif os(macOS)
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: CGSize(width: width, height: height)),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        window.orderOut(nil)
        host.layoutSubtreeIfNeeded()
        retainedWindows.append(window)
        if retainedWindows.count > 8 {
            retainedWindows.removeFirst(retainedWindows.count - 8)
        }
        #else
        _ = view
        #endif
    }

    #if os(visionOS)
    /// Hosts `view` in a real window and returns what it presents to
    /// VoiceOver: every accessibility element's label (and value, when set),
    /// in tree order. This checks what a person actually sees and hears,
    /// not how the source is written.
    static func accessibleText<Content: View>(_ view: Content, width: CGFloat = 640, height: CGFloat = 900,
                                              settle: TimeInterval = 0.3) -> [String] {
        enableAccessibilityAutomation()
        guard let scene = VisibleTestWindow.scene else { return [] }
        let host = UIHostingController(rootView: AnyView(view))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        return collectText(host.view)
    }

    /// A view kept on screen across several checks (for notification and
    /// state-change tests). Call `close()` when done.
    @MainActor final class LiveHost {
        private let window: UIWindow?
        private let host: UIHostingController<AnyView>

        init<Content: View>(_ view: Content, width: CGFloat = 640, height: CGFloat = 900) {
            SwiftUIViewDiagnosticHost.enableAccessibilityAutomation()
            host = UIHostingController(rootView: AnyView(view))
            if let scene = VisibleTestWindow.scene {
                let window = UIWindow(windowScene: scene)
                window.rootViewController = host
                window.frame = CGRect(x: 0, y: 0, width: width, height: height)
                window.makeKeyAndVisible()
                self.window = window
            } else {
                window = nil
            }
            host.view.layoutIfNeeded()
        }

        func accessibleText() -> [String] { SwiftUIViewDiagnosticHost.collectText(host.view) }

        /// The hosting view, for geometry checks.
        var rootView: UIView { host.view }

        /// Runs a named accessibility action (VoiceOver's actions rotor) on the
        /// first element whose label starts with `label`.
        @discardableResult
        func perform(_ action: String, on label: String) -> Bool {
            guard let element = SwiftUIViewDiagnosticHost.elements(host.view).first(where: {
                ($0.accessibilityLabel ?? "").hasPrefix(label)
            }), let custom = element.accessibilityCustomActions?.first(where: { $0.name == action }) else { return false }
            if let handler = custom.actionHandler { return handler(custom) }
            if let target = custom.target as? NSObject { target.perform(custom.selector, with: custom); return true }
            return false
        }

        /// Text in anything the page presented on top of itself (alerts,
        /// confirmation dialogs, sheets).
        func presentedText() -> [String] {
            var texts: [String] = []
            var presented = host.presentedViewController
            while let controller = presented {
                if controller.isViewLoaded { texts += SwiftUIViewDiagnosticHost.collectText(controller.view) }
                presented = controller.presentedViewController
            }
            return texts
        }

        /// Activates the element labelled exactly `label` inside a presented dialog.
        @discardableResult
        func activatePresented(_ label: String) -> Bool {
            var presented = host.presentedViewController
            while let controller = presented {
                if controller.isViewLoaded, let element = SwiftUIViewDiagnosticHost.elements(controller.view).first(where: {
                    $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                }) { return element.accessibilityActivate() }
                presented = controller.presentedViewController
            }
            return false
        }

        /// Activates the first element whose label starts with `label`, the
        /// way VoiceOver's double-tap does. Returns false if none was found.
        @discardableResult
        func activate(_ label: String) -> Bool {
            guard let element = SwiftUIViewDiagnosticHost.elements(host.view).first(where: {
                ($0.accessibilityLabel ?? "").hasPrefix(label)
            }) else { return false }
            return element.accessibilityActivate()
        }

        /// What this window presents (a sheet, a popover) is on screen: its transition has begun.
        /// `presentedViewController` alone is set earlier, before UIKit has started it.
        var isPresentationOnScreen: Bool { host.presentedViewController?.viewIfLoaded?.window != nil }

        /// UIKit starts a presentation after the frame commits. A window taken apart between the
        /// two stops the process ("No source window", candidate 90's recheck: a test ended the
        /// moment its sheet was announced). Such a window is kept until its sheet has started.
        func close() {
            guard let window else { return }
            func takeApart() {
                window.isHidden = true
                window.rootViewController = nil
            }
            guard host.presentedViewController != nil, !isPresentationOnScreen else { return takeApart() }
            Task { @MainActor in
                let started = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
                    self.isPresentationOnScreen || self.host.presentedViewController == nil
                }
                if started { takeApart() } else { window.isHidden = true }
            }
        }
    }

    /// Accessibility elements under `root`, in tree order.
    static func elements(_ root: UIView) -> [NSObject] {
        var found: [NSObject] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ object: NSObject, _ depth: Int) {
            guard depth < 250, seen.insert(ObjectIdentifier(object)).inserted else { return }
            if let view = object as? UIView, view.isHidden || view.alpha < 0.01 { return }
            if object.accessibilityElementsHidden { return }
            if object.isAccessibilityElement { found.append(object) }
            if let children = object.accessibilityElements, !children.isEmpty {
                children.compactMap { $0 as? NSObject }.forEach { visit($0, depth + 1) }
            } else if !(object is UIView) {
                let count = object.accessibilityElementCount()
                if count > 0, count != NSNotFound {
                    for index in 0..<count { (object.accessibilityElement(at: index) as? NSObject).map { visit($0, depth + 1) } }
                }
            }
            (object as? UIView)?.subviews.forEach { visit($0, depth + 1) }
        }
        visit(root, 0)
        return found
    }

    /// VoiceOver text under `root`: each element's label, and value when set.
    static func collectText(_ root: UIView) -> [String] {
        var found: [String] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ object: NSObject, _ depth: Int) {
            guard depth < 250, seen.insert(ObjectIdentifier(object)).inserted else { return }
            if let view = object as? UIView, view.isHidden || view.alpha < 0.01 { return }
            if object.accessibilityElementsHidden { return }
            if object.isAccessibilityElement {
                let label = object.accessibilityLabel ?? ""
                let value = object.accessibilityValue ?? ""
                let text = value.isEmpty ? label : label.isEmpty ? value : "\(label): \(value)"
                if !text.isEmpty { found.append(text) }
            }
            if let children = object.accessibilityElements, !children.isEmpty {
                children.compactMap { $0 as? NSObject }.forEach { visit($0, depth + 1) }
            } else if !(object is UIView) {
                let count = object.accessibilityElementCount()
                if count > 0, count != NSNotFound {
                    for index in 0..<count { (object.accessibilityElement(at: index) as? NSObject).map { visit($0, depth + 1) } }
                }
            }
            (object as? UIView)?.subviews.forEach { visit($0, depth + 1) }
        }
        visit(root, 0)
        return found
    }

    private static var accessibilityEnabled = false

    fileprivate static func enableAccessibilityAutomation() {
        guard !accessibilityEnabled else { return }
        accessibilityEnabled = true
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW) else { return }
        typealias Setter = @convention(c) (CInt) -> Void
        for name in ["_AXSSetAutomationEnabled", "_AXSApplicationAccessibilitySetEnabled"] {
            if let symbol = dlsym(library, name) { unsafeBitCast(symbol, to: Setter.self)(1) }
        }
    }
    #endif

    #if os(macOS)
    /// Mounts a SwiftUI hierarchy in a real AppKit window and writes its current pixels to disk.
    ///
    /// Unlike the lightweight `render` construction probe, this keeps the window onscreen through
    /// a bounded settling interval so SwiftUI `.task` state, AppKit materials, layout passes, and
    /// image decoding can update before capture. The bitmap's logical size is the requested canvas
    /// size while `scale` controls its exact pixel dimensions, making output comparable across Macs.
    @discardableResult
    static func snapshot<Content: View>(
        _ view: Content,
        to outputURL: URL,
        width: CGFloat,
        height: CGFloat,
        scale: CGFloat = 2,
        settleDuration: TimeInterval = 0.6
    ) throws -> URL {
        guard width.isFinite,
              height.isFinite,
              scale.isFinite,
              width > 0,
              height > 0,
              scale > 0 else {
            throw SnapshotError.invalidCanvas(width: width, height: height, scale: scale)
        }

        let pixelWidth = Int((width * scale).rounded())
        let pixelHeight = Int((height * scale).rounded())
        guard pixelWidth > 0, pixelHeight > 0 else {
            throw SnapshotError.invalidCanvas(width: width, height: height, scale: scale)
        }

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let canvasRect = NSRect(x: 0, y: 0, width: width, height: height)
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = canvasRect
        host.autoresizingMask = []
        host.wantsLayer = true
        host.layer?.contentsScale = scale

        let window = NSWindow(
            contentRect: canvasRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.contentView = host
        window.setContentSize(canvasRect.size)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()

        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        host.needsDisplay = true
        host.displayIfNeeded()
        window.displayIfNeeded()

        let deadline = Date().addingTimeInterval(max(0, settleDuration))
        repeat {
            host.needsLayout = true
            host.layoutSubtreeIfNeeded()
            host.needsDisplay = true
            host.displayIfNeeded()
            window.displayIfNeeded()

            guard Date() < deadline else { break }
            let nextPass = min(deadline, Date().addingTimeInterval(0.02))
            _ = RunLoop.main.run(mode: .default, before: nextPass)
        } while Date() < deadline

        // One final synchronous pass after the settling run loop ensures the bitmap sees the same
        // hierarchy AppKit most recently displayed rather than an earlier invalidation frame.
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        window.displayIfNeeded()

        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw SnapshotError.bitmapAllocationFailed(width: pixelWidth, height: pixelHeight)
        }
        bitmap.size = canvasRect.size

        host.cacheDisplay(in: host.bounds, to: bitmap)

        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw SnapshotError.pngEncodingFailed
        }
        try png.write(to: outputURL, options: .atomic)
        return outputURL
    }
    #endif

    #if os(visionOS)
    private static var retainedWindows: [UIWindow] = []
    #elseif os(macOS)
    private static var retainedWindows: [NSWindow] = []
    #endif
}
