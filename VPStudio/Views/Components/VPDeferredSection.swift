import SwiftUI

/// Build a heavy subtree after its parent's getter returns. Erasing the
/// result alone still leaves both getters' temporaries on the 1 MiB stack.
struct VPDeferredSection: View {
    let content: @MainActor () -> AnyView

    var body: some View { content() }
}
