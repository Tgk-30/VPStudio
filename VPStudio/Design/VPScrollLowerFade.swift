import SwiftUI

/// Fades a vertical scroll view's lower edge while there is more below it.
struct VPScrollLowerFade: ViewModifier {
    @State private var moreBelow = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { scroll in
                SetupWizardScrollFadePolicy.showsLowerFade(contentHeight: scroll.contentSize.height,
                    visibleHeight: scroll.containerSize.height, offset: scroll.contentOffset.y + scroll.contentInsets.top)
            } action: { _, more in
                moreBelow = more
            }
            .mask {
                VStack(spacing: 0) {
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: moreBelow ? SetupWizardScrollFadePolicy.fadeHeight : 0)
                }
                .ignoresSafeArea()
            }
    }
}
