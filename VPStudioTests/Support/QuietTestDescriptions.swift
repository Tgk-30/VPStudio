#if os(visionOS)
import SwiftUI
@testable import VPStudio

// A failed check that reads straight from an object, `#require(host.dockPanelFrame)` or
// `#expect(engine.isPlaying)`, prints that object by walking every value it stores. For a mounted
// player that is the whole view tree: 11.6 s of the main thread on candidate 90, enough on a busy
// machine for the app's cut-off to end a healthy process. These say nothing about themselves, so
// the message keeps the value and the check's own words.

private func quietMirror<Subject>(_ subject: Subject) -> Mirror {
    Mirror(subject, children: EmptyCollection<Mirror.Child>())
}

extension SwiftUIViewDiagnosticHost.LiveHost: CustomReflectable {
    nonisolated var customMirror: Mirror { quietMirror(self) }
}

extension VPPlayerEngine: @retroactive CustomReflectable {
    public nonisolated var customMirror: Mirror { quietMirror(self) }
}

extension AppState: @retroactive CustomReflectable {
    public nonisolated var customMirror: Mirror { quietMirror(self) }
}
#endif
