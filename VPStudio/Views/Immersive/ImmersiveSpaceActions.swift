import SwiftUI

/// The two immersive-space actions behind one injectable value, so a mounted
/// test can see which room or cinema was asked for and answer success,
/// failure or cancellation. In the app nothing sets it: every opener and
/// dismisser then calls SwiftUI's own `openImmersiveSpace` and
/// `dismissImmersiveSpace`, exactly as before.
struct ImmersiveSpaceActions: Sendable {
    var open: @MainActor @Sendable (_ id: String) async -> OpenImmersiveSpaceAction.Result
    var dismiss: @MainActor @Sendable () async -> Void

    init(open: @escaping @MainActor @Sendable (_ id: String) async -> OpenImmersiveSpaceAction.Result,
         dismiss: @escaping @MainActor @Sendable () async -> Void) {
        self.open = open
        self.dismiss = dismiss
    }
}

extension EnvironmentValues {
    /// Nil (the default): the system actions.
    @Entry var immersiveSpaceActions: ImmersiveSpaceActions? = nil
}

/// Use in place of `@Environment(\.openImmersiveSpace)`, under the same
/// property name, so every call site reads as before:
/// `await openImmersiveSpace(id: spaceID)`.
@MainActor @propertyWrapper
struct ImmersiveSpaceOpener: DynamicProperty {
    @Environment(\.openImmersiveSpace) private var system
    @Environment(\.immersiveSpaceActions) private var injected

    init() {}

    var wrappedValue: Self { self }

    func callAsFunction(id: String) async -> OpenImmersiveSpaceAction.Result {
        if let injected { return await injected.open(id) }
        return await system(id: id)
    }
}

/// Use in place of `@Environment(\.dismissImmersiveSpace)`, under the same
/// property name: `await dismissImmersiveSpace()`.
@MainActor @propertyWrapper
struct ImmersiveSpaceDismisser: DynamicProperty {
    @Environment(\.dismissImmersiveSpace) private var system
    @Environment(\.immersiveSpaceActions) private var injected

    init() {}

    var wrappedValue: Self { self }

    func callAsFunction() async {
        if let injected { return await injected.dismiss() }
        await system()
    }
}
